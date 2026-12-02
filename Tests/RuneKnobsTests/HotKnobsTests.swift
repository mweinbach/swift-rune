import Foundation
import Testing
@testable import Rune
@testable import RuneKnobs

@Suite("Phase 2 Hot Knobs (Live Channels, Interactive Editors & Disk Sync)", .serialized)
struct HotKnobsTests {
    private struct KnobTestState {
        var knobs = Knobs()
    }

    @Test("KnobRegistry.liveFloat and liveColor update Live<T> channels with zero view rebuilds")
    func knobRegistryLiveChannelsZeroCommits() {
        let reg = KnobRegistry()
        let opacityKnob = Knob.float("opacity", min: 0, max: 1, default: 0.5)
        let tintKnob = Knob.color("tint", default: Color.srgb(0.2, 0.4, 0.8))

        let (liveOpacity, tok1) = reg.liveFloat(opacityKnob)
        let (liveTint, tok2) = reg.liveColor(tintKnob)
        defer {
            reg.removeObserver("opacity", id: tok1)
            reg.removeObserver("tint", id: tok2)
        }

        var viewBuilds = 0
        let rt = Runtime<KnobTestState>(
            state: KnobTestState(),
            viewport: Vec2(200, 200),
            pixelScale: 2.0
        ) { _, _ in
            viewBuilds += 1
            return el()
                .key("box")
                .size(100, 100)
                .liveOpacity(liveOpacity.binding)
                .liveFill(liveTint.binding)
        }

        _ = rt.frame(at: 0.0)
        #expect(viewBuilds == 1)

        // Mutate registry knobs -> Live channels update directly without rebuilding view!
        reg.set(opacityKnob, 0.9)
        reg.setValue(tintKnob, .color(Color.srgb(0.9, 0.1, 0.2)))
        _ = rt.frame(at: 0.05)

        #expect(liveOpacity.get() == 0.9)
        #expect(liveTint.get().r > 0.75) // linear 0.9^2.2 ~= 0.787
        #expect(viewBuilds == 1) // 0 view commits!
    }

    @Test("KnobPanel renders interactive controls for color, text, vec2, and spring knobs")
    func knobPanelInteractiveComplexRows() {
        let colorK = Knob.color("accent", default: Color.srgb(0.2, 0.5, 0.9))
        let textK = Knob.text("heading", default: "Hello")
        let vecK = Knob.vec2("offset", default: Vec2(10, 20), min: -50, max: 50)
        let springK = Knob.spring("motion", default: Spring(duration: 0.3, bounce: 0.1))

        let group = KnobGroup("Design", knobs: [colorK, textK, vecK, springK])
        var st = KnobTestState()
        st.knobs.open = true
        st.knobs.expandedColor = "accent"

        let rt = Runtime<KnobTestState>(
            state: st,
            viewport: Vec2(500, 600),
            pixelScale: 2.0
        ) { state, _ in
            RuneKnobs.inline(
                knobs: state.knobs,
                groups: [group],
                style: .dark(),
                keyPath: \KnobTestState.knobs
            )
        }

        _ = rt.frame(at: 0.0)
        #expect(rt.element(byKey: "knob-accent-preset-0") != nil)
        #expect(rt.element(byKey: "knob-accent-track-R") != nil)
        #expect(rt.element(byKey: "knob-heading-input") != nil)
        #expect(rt.element(byKey: "knob-offset-pad") != nil)
        #expect(rt.element(byKey: "knob-motion-sp-Bouncy") != nil)

        // Click spring "Bouncy" preset -> updates spring knob live
        if let bouncy = rt.element(byKey: "knob-motion-sp-Bouncy") {
            let p = Vec2(bouncy.rect[0] + bouncy.rect[2] * 0.5, bouncy.rect[1] + bouncy.rect[3] * 0.5)
            rt.pointerMove(to: p, at: 0.1)
            rt.pointerDown(at: p, at: 0.11)
            rt.pointerUp(at: p, at: 0.12)
            _ = rt.frame(at: 0.13)
        }
        #expect(abs(rt.state.knobs.getSpring(springK).bounce - 0.35) < 0.001)
    }

    @Test("KnobRegistry.DiskSync persists knobs JSON and suppresses self-write echoes")
    func knobDiskSyncRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-hot-knobs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("knobs.json")
        var k = Knobs()
        let spacing = Knob.float("spacing", min: 0, max: 32, default: 8)
        k.set(spacing, 16)
        try k.save(to: file)

        final class ReloadBox: @unchecked Sendable {
            let lock = NSLock()
            var snapshots: [KnobSnapshot] = []
            func add(_ s: KnobSnapshot) { lock.lock(); snapshots.append(s); lock.unlock() }
            func count() -> Int { lock.lock(); defer { lock.unlock() }; return snapshots.count }
            func last() -> KnobSnapshot? { lock.lock(); defer { lock.unlock() }; return snapshots.last }
        }
        let box = ReloadBox()
        let sync = try KnobRegistry.DiskSync(url: file) { res in
            if case .success(let snap) = res { box.add(snap) }
        }
        defer { sync.stop() }
        try await Task.sleep(for: .milliseconds(80))

        // Self-write should be echo-suppressed
        k.set(spacing, 20)
        try sync.write(k)
        try await Task.sleep(for: .milliseconds(120))
        #expect(box.count() == 0)

        // External write triggers reload
        var ext = Knobs()
        ext.set(spacing, 28)
        try ext.save(to: file)

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline, box.count() == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(box.last()?.values["spacing"] == 28)
    }
}
