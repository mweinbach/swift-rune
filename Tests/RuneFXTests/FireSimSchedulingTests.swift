import Testing
@testable import RuneFX

@Suite("Fire simulation clocks and resize reuse")
struct FireSimSchedulingTests {
    private let shape = FxShape.rounded(x: 0, y: 0, w: 80, h: 40, radius: 5)
    private let rect = FxRect(x: 0, y: 0, w: 80, h: 80)
    private let p = FireParams()

    @Test func anchoredTimestampsAndBudget() throws {
        let sim = FireSim()
        var steps: [Float] = []
        for frame in 0..<12 {
            sim.beginFrame()
            _ = sim.plan(layer: Fx.fire(p).on(shape).at(3.15), params: p, domain: rect)
            guard case .planned(let batch) = sim.phase(at: 0) else {
                Issue.record("Frame should warm")
                return
            }
            #expect(batch.steps == 6)
            #expect(batch.start.isReset == (frame == 0))
            #expect(batch.warmupRemaining == (11 - frame) * 6)
            #expect(sim.warmingUp)
            steps += (0..<batch.steps).map { batch.time(atStep: $0) }
            #expect(sim.stepCPU())
            #expect(!sim.pending)
            #expect(sim.warmingUp == (frame < 11))
        }
        #expect(sim.simTime(at: 0) == 3.15)
        let full = FireSimClock().schedule(3.15, frozen: false, budget: 72)
        #expect(steps.map(\.bitPattern) == (0..<72).map { full.stepTime($0).bitPattern })
    }

    @Test func frozenRewindJitterAndBadTimestamps() {
        let start = FireSimClock().schedule(5, frozen: false, budget: 6)
        let jitter = start.next.schedule(5 - 0.00005, frozen: false, budget: 6)
        #expect(!jitter.reset && jitter.anchor == 5)
        let rewind = start.next.schedule(4.5, frozen: false, budget: 6)
        #expect(rewind.reset && rewind.next.remaining == 66)
        let freeze = rewind.next.schedule(90, frozen: true, budget: 6)
        #expect(!freeze.reset && freeze.steps == 66 && freeze.next.time == 4.5)
        #expect(freeze.next.schedule(100, frozen: true, budget: 6).steps == 0)
        let sync = start.next.schedule(6, frozen: false, budget: 72)
        #expect(sync.steps == 66 && !sync.reset && sync.next.time == 6)
        let hitch = sync.next.schedule(.greatestFiniteMagnitude, frozen: false, budget: 6)
        #expect(hitch.steps == 4)
        for bad in [Float.nan, .infinity, -.infinity] {
            #expect(FireSimClock().schedule(bad, frozen: false, budget: 6).anchor == 0)
            #expect(start.next.schedule(bad, frozen: false, budget: 6).anchor == 5)
            #expect(freeze.next.schedule(bad, frozen: false, budget: 6).steps == 0)
        }
    }

    @Test func resizedGridsRefineWithoutExceedingBudget() {
        let sim = FireSim()
        let layer = Fx.fire(p).on(shape)
        sim.setSyncWarmup(true)
        sim.beginFrame()
        _ = sim.plan(layer: layer, params: p, domain: rect)
        #expect(sim.plannedSteps(at: 0) == 72)
        sim.stepCPU()
        sim.setSyncWarmup(false)
        let firstID = sim.gridID(at: 0)
        let larger = FxRect(x: 0, y: -40, w: 80, h: 120)
        var sawPair = false
        for i in 1...36 {
            sim.beginFrame()
            let placed = sim.place(layer: layer.at(Float(i) / 60), params: p, domain: larger, frozen: false)
            #expect(placed.index == 0)
            #expect(sim.gridCount == 1)
            #expect(sim.plannedSteps(at: 0) <= 6)
            if sim.activeGridIDs.count == 2 {
                #expect(i >= 12)
                sawPair = true
            }
            if i == 1 {
                #expect(placed.origin == SIMD2(-20, -40))
                #expect(placed.fadeWidth == 120)
            }
            sim.stepCPU()
        }
        #expect(sawPair)
        #expect(firstID != sim.gridID(at: 0))
        #expect(sim.activeGridIDs.count == 1)
        #expect(!sim.warmingUp)
    }

    @Test func exactSizeForReducedMotionAndWarmupGrace() {
        let sim = FireSim()
        let layer = Fx.fire(p).on(shape)
        sim.beginFrame()
        let a = sim.plan(layer: layer, params: p, domain: rect, frozen: true)
        #expect(sim.plannedSteps(at: a.gridIndex) == 72)
        sim.stepCPU()
        for _ in 0..<FireSim.gridGraceFrames {
            sim.beginFrame()
            #expect(!sim.warmingUp)
        }
        sim.beginFrame()
        let b = sim.plan(layer: layer, params: p, domain: rect, frozen: true)
        #expect(b.gridIndex == a.gridIndex && !sim.pending)
        sim.beginFrame()
        let resized = sim.plan(layer: layer, params: p, domain: FxRect(x: 0, y: 0, w: 82, h: 80), frozen: true)
        #expect(resized.gridIndex != a.gridIndex)
        #expect(sim.plannedSteps(at: resized.gridIndex) == 72)
    }

    @Test func boundedDomainAndAtomicRecording() {
        for dim in [Float(0), -20, 257, 769, 100_000, .nan, .infinity, .greatestFiniteMagnitude] {
            let grid = FireGridLayout.ideal(for: FxRect(x: 0, y: 0, w: dim, h: dim))
            #expect(grid.size.x * grid.size.y <= 65_536)
            #expect((8...512).contains(grid.size.x) && (8...512).contains(grid.size.y))
            #expect(grid.cell.isFinite && grid.cell > 0)
        }
        let sim = FireSim()
        sim.beginFrame()
        _ = sim.plan(layer: Fx.fire(p).on(shape).at(1), params: p, domain: rect)
        enum DriverError: Error { case rejected }
        #expect(throws: DriverError.self) {
            try sim.recordPlans { _, _ in throw DriverError.rejected }
        }
        #expect(sim.simTime(at: 0) == nil)
        #expect(sim.plannedSteps(at: 0) == 6)
        #expect(sim.stepCPU())
        #expect(sim.simTime(at: 0) == 1 - 66 * FireSim.dt)
    }
}
