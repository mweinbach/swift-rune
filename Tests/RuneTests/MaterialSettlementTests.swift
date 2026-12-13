import Testing
import RuneMotion
@testable import Rune
#if os(macOS)
import AppKit
import QuartzCore
#endif

@Suite("System material admission and Metal transaction settlement")
struct MaterialSettlementTests {
    private func draw(_ id: UInt64, x: Float = 0) -> MaterialDraw {
        MaterialDraw(id: id, material: .glass,
                     rect: MotionRect(left: x, top: 20, right: x + 168, bottom: 96),
                     radius: 12, continuous: true, opacity: 0.75)
    }

    @Test func matchingConsumesEachVisibleSlotExactlyOnce() {
        let a = draw(1), b = draw(1, x: 200), c = draw(3)
        let slots = [a.points(scale: 2), nil, b.points(scale: 2)]
        func matches(_ draws: [MaterialDraw], limit: Int = 4) -> Bool {
            MaterialSettlement.matches(slotCount: slots.count, slotAt: { slots[$0] }, draws: draws,
                                       scale: 2, limit: limit, resolve: { $0 })
        }
        #expect(matches([a, b]))
        #expect(matches([b, a]))
        #expect(!matches([a, a]))
        #expect(!matches([a]))
        #expect(!matches([a, b, c]))
        #expect(matches([a, b, c], limit: 2))
        var invisible = c
        invisible.opacity = 0.001
        #expect(matches([a, invisible, b]))
        #expect(!matches([b, c]))
        var changed = b
        changed.continuous = false
        #expect(!matches([a, changed]))
        changed = b
        changed.opacity = 0.7
        #expect(!matches([a, changed]))
        changed = b
        changed.radius = 11
        #expect(!matches([a, changed]))
        var legacy = a.points(scale: 2)
        legacy.material = .popover
        #expect(MaterialSettlement.matches(slotCount: 128, slotAt: { $0 == 127 ? legacy : nil },
                                           draws: [a], scale: 2, limit: 4, resolve: { _ in .popover }))
        #expect(!MaterialSettlement.matches(slotCount: 129, slotAt: { _ in nil },
                                            draws: [], scale: 2, limit: 4, resolve: { $0 }))
    }

    @Test(arguments: [MaterialMode.auto, .native, .legacy])
    func aStaticHostUnblocksTheLoopGateThenResyncsOnChangeOrHide(mode: MaterialMode) {
        var settlement = MaterialSettlement()
        var flag = PresentSyncFlag()
        func blocked(hasHost: Bool = true) -> Bool {
            settlement.requiresSync(mode: mode, hasHost: hasHost, shown: true, flag: flag)
        }
        let inserted = settlement.step(mode: mode, visible: true, shown: false, matches: false, flag: &flag)
        #expect(inserted == true)
        #expect(flag.materials && blocked())
        for tick in 1...3 {
            let value = settlement.step(mode: mode, visible: true, shown: true, matches: true, flag: &flag)
            #expect(value == nil)
            #expect(settlement.stableFrames == UInt8(tick))
            #expect(!LoopGate(untouched: true, nativeBlocking: blocked()).allowed)
        }
        let settled = settlement.step(mode: mode, visible: true, shown: true, matches: true, flag: &flag)
        #expect(settled == false)
        #expect(!flag.materials && !blocked())
        #expect(LoopGate(untouched: true, nativeBlocking: blocked()).allowed)
        #expect(blocked(hasHost: false))
        let changed = settlement.step(mode: mode, visible: true, shown: true, matches: false, flag: &flag)
        #expect(changed == true)
        #expect(settlement.stableFrames == 0)
        #expect(blocked())
        for _ in 1...4 {
            settlement.step(mode: mode, visible: true, shown: true, matches: true, flag: &flag)
        }
        let hiding = settlement.step(mode: mode, visible: false, shown: true, matches: false, flag: &flag)
        #expect(hiding == true)
        #expect(settlement.pendingHide && flag.materials)
        let hidden = settlement.finishHide(flag: &flag)
        #expect(hidden == false)
        #expect(!settlement.requiresSync(mode: mode, hasHost: true, shown: false, flag: flag))
    }

    @Test func untrackedAndLaunchFlagsDoNotClobberOtherTransactions() {
        var flag = PresentSyncFlag(moving: true, live: true, dotCycles: true, nativeViews: true)
        var state = MaterialSettlement()
        let launch = flag.setLaunch(true)
        #expect(launch == nil)
        state.step(mode: .legacy, visible: true, shown: false, matches: false, flag: &flag)
        let hiding = state.step(mode: .legacy, visible: false, shown: true, matches: false, flag: &flag)
        #expect(hiding == nil)
        let hidden = state.finishHide(flag: &flag)
        #expect(hidden == nil)
        let launched = flag.setLaunch(false)
        #expect(launched == nil)
        #expect(flag == PresentSyncFlag(moving: true, live: true, dotCycles: true, nativeViews: true))
        flag = .init()
        state.step(mode: .unsynced, visible: true, shown: true, matches: true, flag: &flag)
        #expect(!flag.isSynced)
        #expect(state.requiresSync(mode: .unsynced, hasHost: true, shown: true, flag: flag))
        state.step(mode: .fallback, visible: true, shown: false, matches: false, flag: &flag)
        #expect(!state.active && !flag.materials)
    }

    @Test func ownContentAndCompositorMotionPreventQuietComparisons() {
        for moving in [false, true] {
            for own in [false, true] {
                let canCompare = QuietAppWake.canCompare(compositorAnimating: moving, drawsOwnContent: own)
                #expect(canCompare == (!moving && !own))
            }
        }
    }

    @Test(arguments: [false, true])
    func paintOrderCapAndFallbackMetadataAgreeAcrossFramePaths(gpu: Bool) throws {
        let app = App(size: Vec2(200, 120), state: 7) { count, _ in
            var root: El<Int> = el().size(200, 120)
            root = root.child(el().key("outside").absolute(x: -16, y: 12).size(16, 16).systemMaterial(.glass))
            root = root.child(el().key("dim").absolute(x: 5, y: 4).size(16, 16).systemMaterial(.glass).dim(0))
            for index in 0..<count {
                root = root.child(el().key("card\(index)").absolute(x: Float(index) * 24, y: 34)
                    .size(20, 36).rounded(7).systemMaterial(.popover))
            }
            return root
        }.maxNativeMaterials(6)
        let runtime = app.makeRuntime(pixelScale: 2)
        runtime.nativeMaterials = true
        #expect(app.intoSpec().maxNativeMaterials == 6)
        #expect(runtime.maxNativeMaterials == 6)
        func paint(_ t: Double) {
            if gpu {
                let frame = runtime.renderFrame(at: t)
                #expect(frame.materials == runtime.systemMaterials())
            } else {
                _ = runtime.frame(at: t)
            }
        }
        paint(0)
        let slots = runtime.systemMaterials()
        #expect(slots.map(\.rect.left) == [0, 48, 96, 144, 192, 240])
        #expect(slots.allSatisfy { $0.material == .popover && $0.radius == 14 })
        #expect(runtime.element(byKey: "card5")?.materialFallback == false)
        #expect(runtime.element(byKey: "card6")?.materialFallback == true)
        #expect(runtime.element(byKey: "dim")?.materialFallback != true)
        #expect(runtime.element(byKey: "outside")?.materialFallback != true)
        #expect(runtime.materialFallbackWarned == (MaterialMode.launchMode != .fallback))
        runtime.setMaxNativeMaterials(6)
        #expect(runtime.materialFallbackWarned == (MaterialMode.launchMode != .fallback))
        runtime.setMaxNativeMaterials(7)
        #expect(!runtime.materialFallbackWarned)
        paint(0.1)
        #expect(runtime.systemMaterials().count == 7)
        #expect(runtime.element(byKey: "card6")?.materialFallback == false)
        #expect(!runtime.materialFallbackWarned)
        runtime.setMaxNativeMaterials(-1)
        paint(0.2)
        #expect(runtime.maxNativeMaterials == 0)
        #expect(runtime.systemMaterials().isEmpty)
        #expect(runtime.element(byKey: "card0")?.materialFallback == true)
        runtime.setMaxNativeMaterials(Int.max)
        #expect(runtime.maxNativeMaterials == 64)
        paint(0.3)
        #expect(runtime.systemMaterials().count == 7)
        #expect(!runtime.materialFallbackWarned)
    }

    #if os(macOS)
    @Test @MainActor func transactionIsChosenBeforeDrawableAndHeldUntilHidePresents() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        defer { window.close() }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        view.wantsLayer = true
        let layer = CAMetalLayer()
        view.layer = layer
        RuneMaterialHost.install(view, in: window)
        var host: RuneMaterialHost?
        func submit(_ draws: [MaterialDraw], sync: Bool) {
            let prior = RuneMaterialHost.prepareForDrawable(host: &host, draws: draws, in: view, layer: layer,
                                                           scale: 2, mode: .legacy, limit: 4)
            #expect(layer.presentsWithTransaction == sync)
            let during = RuneMaterialHost.present(host: &host, draws: draws, in: view, layer: layer,
                                                  scale: 2, mode: .legacy) { $0 }
            #expect(during == sync)
            RuneMaterialHost.finishDrawable(host: host, layer: layer, mode: .legacy, inherited: prior)
        }
        let slot = draw(11)
        submit([slot], sync: true)
        for _ in 1...3 { submit([slot], sync: true) }
        submit([slot], sync: false)
        submit([slot], sync: false)
        submit([], sync: true)
        #expect(!layer.presentsWithTransaction)
    }
    #endif
}
