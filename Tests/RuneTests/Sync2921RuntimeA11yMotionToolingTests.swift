import Foundation
import Testing
@testable import Rune
import RuneMotion
import RuneRef

// MARK: - 1. MotionGate Wave 1B Parity

@Suite("Sync2921 MotionGate Wave 1B Parity", .serialized)
struct Sync2921MotionGateWave1BTests {
    private func makeSnap(
        rect: [Float],
        vis: [Float]? = nil,
        op: Float = 1.0,
        scale: Float = 1.0,
        textRect: [Float]? = nil,
        flags: UInt8 = 0
    ) -> MotionGateSnap {
        MotionGateSnap(
            rect: rect,
            vis: vis ?? rect,
            textRect: textRect,
            op: op,
            scale: scale,
            flags: flags
        )
    }

    private func addSample(
        _ rec: MotionGateRecording,
        path: String,
        frame: Int,
        snap: MotionGateSnap,
        paint: MotionGatePaint? = nil,
        text: String? = nil,
        parent: Int? = nil
    ) {
        let idx = rec.track(path, parent: parent)
        rec.tracks[idx].frames.append((frame, snap))
        rec.tracks[idx].paint.append(paint)
        if let text { rec.tracks[idx].text = text }
    }

    @Test("MOTION_GATE_RULES includes all 7 Wave 1B rules")
    func rulesCatalogContainsWave1BRules() {
        let names = Set(MOTION_GATE_RULES.map(\.kind))
        let expected = [
            "bad-handover",
            "step-snap",
            "excursion",
            "ink-overlap",
            "scroll-fight",
            "transient-dwell",
            "invariant",
        ]
        for rule in expected {
            #expect(names.contains(rule), "Missing rule: \(rule)")
        }
    }

    @Test("bad-handover: clean pairing suppresses pop-out/pop-in and detects broken handovers")
    func badHandoverCleanAndBrokenCases() {
        // 1. Clean handover: track A ends at frame 9 (unmounted on frame 10), track B mounts at frame 10 at the same rect & opacity.
        let clean = MotionGateRecording(size: (400, 300), hz: 60.0)
        clean.frames = 25
        clean.inputs.append((10, "click"))
        for f in 0..<25 {
            if f < 10 {
                addSample(clean, path: "a", frame: f, snap: makeSnap(rect: [20, 20, 60, 40], op: 1.0))
            }
            if f >= 10 {
                addSample(clean, path: "b", frame: f, snap: makeSnap(rect: [20, 20, 60, 40], op: 1.0))
            }
        }
        clean.handover(frame: 10, from: "a", to: "b", fromRect: [20, 20, 60, 40], toRect: [20, 20, 60, 40])
        let cleanKinds = motionGateCheck(clean).map(\.kind)
        #expect(!cleanKinds.contains("bad-handover"), "Clean handover should not flag bad-handover: \(cleanKinds)")
        #expect(!cleanKinds.contains("pop-out"), "Clean handover should suppress pop-out: \(cleanKinds)")
        #expect(!cleanKinds.contains("pop-in"), "Clean handover should suppress pop-in: \(cleanKinds)")

        // 2. Broken handover: large position jump & opacity mismatch.
        let jumped = MotionGateRecording(size: (400, 300), hz: 60.0)
        jumped.frames = 25
        jumped.inputs.append((10, "click"))
        for f in 0..<25 {
            if f < 10 {
                addSample(jumped, path: "a", frame: f, snap: makeSnap(rect: [20, 20, 60, 40], op: 1.0))
            }
            if f >= 10 {
                addSample(jumped, path: "b", frame: f, snap: makeSnap(rect: [220, 20, 60, 40], op: 0.4))
            }
        }
        jumped.handover(frame: 10, from: "a", to: "b", fromRect: [20, 20, 60, 40], toRect: [220, 20, 60, 40])
        let jumpedFindings = motionGateCheck(jumped).filter { $0.kind == "bad-handover" }
        #expect(!jumpedFindings.isEmpty, "Position/opacity jump should trigger bad-handover")

        // 3. Missing target track triggers bad-handover.
        let missing = MotionGateRecording(size: (400, 300), hz: 60.0)
        missing.frames = 15
        for f in 0..<5 {
            addSample(missing, path: "a", frame: f, snap: makeSnap(rect: [20, 20, 60, 40], op: 1.0))
        }
        missing.handover(frame: 5, from: "a", to: "never-mounted", fromRect: [20, 20, 60, 40], toRect: [20, 20, 60, 40])
        #expect(motionGateCheck(missing).contains { $0.kind == "bad-handover" })
    }

    @Test("step-snap detects sudden step from rest even when followed by settle frames")
    func stepSnapDetectsMidFlightJump() {
        let rec = MotionGateRecording(size: (400, 300), hz: 60.0)
        rec.frames = 24
        for f in 0..<24 {
            let x: Float
            if f < 10 {
                x = 20.0 // at rest
            } else if f < 15 {
                // sudden +24 pt step from rest, then small settle steps
                x = 44.0 + Float(f - 10) * 1.5
            } else {
                x = 50.0
            }
            addSample(rec, path: "slider", frame: f, snap: makeSnap(rect: [x, 40, 40, 24], op: 1.0))
        }
        let kinds = motionGateCheck(rec).map(\.kind)
        #expect(kinds.contains("step-snap"), "Expected step-snap, got \(kinds)")
    }

    @Test("excursion flags out-and-back y path within 2s window and stays quiet on monotonic travel")
    func excursionOscillationVsMonotonic() {
        let osc = MotionGateRecording(size: (400, 300), hz: 60.0)
        osc.frames = 60
        for f in 0..<60 {
            let y: Float
            if f < 10 {
                y = 40.0
            } else if f < 20 {
                y = 40.0 + Float(f - 10) * 6.0 // travels out to 100
            } else if f < 30 {
                y = 100.0 - Float(f - 20) * 6.0 // returns back to 40
            } else {
                y = 40.0
            }
            addSample(osc, path: "wobble", frame: f, snap: makeSnap(rect: [40, y, 50, 30], op: 1.0))
        }
        let oscFindings = motionGateCheck(osc).filter { $0.kind == "excursion" }
        #expect(!oscFindings.isEmpty, "Out-and-back y path should emit excursion")

        let mono = MotionGateRecording(size: (400, 300), hz: 60.0)
        mono.frames = 60
        for f in 0..<60 {
            let y = 20.0 + Float(f) * 3.0
            addSample(mono, path: "glide", frame: f, snap: makeSnap(rect: [40, y, 50, 30], op: 1.0))
        }
        let monoFindings = motionGateCheck(mono).filter { $0.kind == "excursion" }
        #expect(monoFindings.isEmpty, "Monotonic y travel should not emit excursion: \(monoFindings)")
    }

    @Test("ink-overlap flags crossing text siblings and skips empty unpainted text leaves (d2d923821)")
    func inkOverlapAndEmptyLeafSkip() {
        var paintedBox = MotionGatePaint()
        paintedBox.colors[MotionGatePaint.cFill] = Color(r: 0.2, g: 0.5, b: 0.9, a: 1.0)
        #expect(paintedBox.paintsBox)
        let unpaintedBox = MotionGatePaint()
        #expect(!unpaintedBox.paintsBox)

        let crossing = MotionGateRecording(size: (400, 300), hz: 60.0)
        crossing.frames = 12
        let rootIdx = crossing.track("/0")
        for f in 0..<12 {
            addSample(crossing, path: "/0", frame: f, snap: makeSnap(rect: [0, 0, 400, 300]))
            addSample(
                crossing,
                path: "/0/a",
                frame: f,
                snap: makeSnap(rect: [10, 10, 80, 24], textRect: [10, 10, 60, 18], flags: MotionGateSnapFlags.text),
                paint: paintedBox,
                text: "Hello",
                parent: rootIdx
            )
            let bx: Float = f >= 4 ? 20.0 : 120.0
            addSample(
                crossing,
                path: "/0/b",
                frame: f,
                snap: makeSnap(rect: [bx, 10, 80, 24], textRect: [bx, 10, 60, 18], flags: MotionGateSnapFlags.text),
                paint: paintedBox,
                text: "World",
                parent: rootIdx
            )
        }
        #expect(motionGateCheck(crossing).contains { $0.kind == "ink-overlap" })

        // Empty unpainted text leaf (`textRect == nil`, `paintsBox == false`) must NOT trigger ink-overlap.
        let emptyLeaf = MotionGateRecording(size: (400, 300), hz: 60.0)
        emptyLeaf.frames = 12
        let emptyRoot = emptyLeaf.track("/0")
        for f in 0..<12 {
            addSample(emptyLeaf, path: "/0", frame: f, snap: makeSnap(rect: [0, 0, 400, 300]))
            addSample(
                emptyLeaf,
                path: "/0/visible",
                frame: f,
                snap: makeSnap(rect: [10, 10, 80, 24], textRect: [10, 10, 60, 18], flags: MotionGateSnapFlags.text),
                paint: paintedBox,
                text: "Visible",
                parent: emptyRoot
            )
            addSample(
                emptyLeaf,
                path: "/0/placeholder",
                frame: f,
                snap: makeSnap(rect: [10, 10, 80, 24], textRect: nil, flags: MotionGateSnapFlags.text),
                paint: unpaintedBox,
                text: "",
                parent: emptyRoot
            )
        }
        #expect(!motionGateCheck(emptyLeaf).contains { $0.kind == "ink-overlap" })
    }

    @Test("scroll-fight flags conflicting pinned scroll jumps and transient-dwell flags short flaps")
    func scrollFightAndTransientDwell() {
        let sf = MotionGateRecording(size: (400, 300), hz: 60.0)
        for f in 0..<30 {
            sf.frames = f + 1
            let y: Float = (f % 2 == 0) ? Float(f) * 12.0 : max(0, Float(f) * 12.0 - 45.0)
            sf.scrollSamples([
                MotionGateScrollSample(path: "feed", offsetY: y, maxY: 2000.0, pinned: true),
            ])
        }
        let sfFindings = motionGateCheck(sf).filter { $0.kind == "scroll-fight" }
        #expect(!sfFindings.isEmpty, "Opposing pinned scroll jumps should trigger scroll-fight")

        // Transient-dwell sub-case B: leaf ink element appears for only 2 frames (33 ms < 120 ms) with no user input.
        let td = MotionGateRecording(size: (400, 300), hz: 60.0)
        td.frames = 20
        for f in 8...9 {
            addSample(
                td,
                path: "flash-badge",
                frame: f,
                snap: makeSnap(rect: [20, 20, 60, 24], op: 1.0, flags: MotionGateSnapFlags.ink)
            )
        }
        let tdFindings = motionGateCheck(td).filter { $0.kind == "transient-dwell" }
        #expect(!tdFindings.isEmpty, "Brief unprompted 2-frame ink appearance should trigger transient-dwell")
        #expect(motionGateMetrics(td).transientFlaps >= 1)
    }

    @Test("MotionGatePaint per-corner radius snap and MotionGateCellMetrics aggregation")
    func perCornerRadiusAndCellMetrics() {
        var paintA = MotionGatePaint()
        paintA.colors[MotionGatePaint.cFill] = Color(r: 0.2, g: 0.5, b: 0.9, a: 1.0)
        paintA.sizes[MotionGatePaint.sRadius] = 4.0
        #expect(paintA.paintsBox)
        #expect(paintA.corners == [4, 4, 4, 4], "Uniform radius assignment should sync corners automatically")

        var paintB = paintA
        paintB.corners = [4.0, 24.0, 4.0, 4.0] // single-corner jump

        let rec = MotionGateRecording(size: (400, 300), hz: 60.0)
        rec.frames = 15
        for f in 0..<15 {
            rec.frameCpuMs.append(f == 5 ? 30.0 : 2.0) // frame 5 exceeds 16.67 ms budget -> positive hitchMsPerS
            addSample(
                rec,
                path: "card",
                frame: f,
                snap: makeSnap(rect: [10, 10, 120, 80], op: 1.0),
                paint: f < 7 ? paintA : paintB
            )
        }
        let findings = motionGateCheck(rec)
        #expect(findings.contains { $0.kind == "snap" && $0.detail.contains("radius") }, "Per-corner jump should flag radius snap: \(findings)")

        let metrics = motionGateMetrics(rec)
        #expect(metrics.hitchMsPerS > 0.0, "Over-budget frame CPU sample should yield positive hitchMsPerS")
    }
}

// MARK: - 2. Playground & ElLift Wave 1B Parity

@Suite("Sync2921 Playground Wave 1B Parity", .serialized)
struct Sync2921PlaygroundWave1BTests {
    private struct ParentState {
        var child: Int = 0
    }

    @Test("El.liftHandlers preserves Wave 1A/1B ElColdData properties, DropSpec closures, and ElementHandlers")
    func elLiftPreservesAllWave1BSlots() {
        var focusChanged = 0
        var mounted = 0
        var lockedDelta = Vec2.zero
        var boundPath: String? = nil

        var child: El<Int> = col()
            .key("lifted-box")
            .size(160, 80)
            .bg(Color(r: 0.1, g: 0.2, b: 0.3, a: 1))
            .layerOpacity(0.75)
            .backdropBlur(12.0)
            .corners(4, 8, 12, 16)
            .description("Helpful a11y description")
            .inline(at: 0, slot: InlineBox(width: 16, height: 16), child: text("inline"))
            .onFocusChange { (s: inout Int, focused: Bool, _: inout Tx) in
                if focused { s += 10 }
                focusChanged += 1
            }
            .onMount { (s: inout Int, _: inout Tx) in
                s += 1
                mounted += 1
            }
            .pointerLock { (s: inout Int, d: Vec2, _: inout Tx) in
                s += Int(d.x)
                lockedDelta = d
            }
            .acceptsDrag { (s: Int, _) in s >= 0 }
            .onDropFiles { (s: inout Int, _, _: inout Tx) in s += 5 }
        child.handlers.onPathBind = { path, bind in
            boundPath = path
            bind.child(text("bound-child"))
        }

        var childBox = 0
        var parentReceiver = ParentState(child: 0)
        let lifted: El<ParentState> = child.liftHandlers(
            isValid: { true },
            get: { childBox },
            set: { childBox = $0 }
        )

        #expect(lifted.elLayerOpacity == 0.75)
        #expect(lifted.backdropBlur == 12.0)
        #expect(lifted.corners == Corners(4, 8, 12, 16))
        #expect(lifted.a11yDescription == "Helpful a11y description")
        #expect(lifted._cold?.inlineBoxes?.count == 1)
        #expect(lifted.handlers.drop != nil)

        var tx = Tx()
        lifted.handlers.onFocusChange?(&parentReceiver, true, &tx)
        lifted.handlers.onMount?(&parentReceiver, &tx)
        lifted.handlers.pointerLockHandler?(&parentReceiver, Vec2(7, -3), &tx)
        #expect(lifted.handlers.drop?.acceptsDrag?(parentReceiver, DropInfo()) == true)
        lifted.handlers.drop?.onDropFiles?(&parentReceiver, [], &tx)
        var parentBind = PathBind<ParentState>()
        lifted.handlers.onPathBind?("/0/@lifted-box", &parentBind)
        #expect(parentBind.children.count == 1)

        #expect(childBox == 23) // 10 + 1 + 7 + 5
        #expect(focusChanged == 1)
        #expect(mounted == 1)
        #expect(lockedDelta == Vec2(7, -3))
        #expect(boundPath == "/0/@lifted-box")
    }

    @Test("El.liftHandlers preserves El.onA11yAction delegates into lifted child state")
    func elLiftPreservesOnA11yActionDelegate() {
        var childState = 0
        var handledKeys: [String] = []
        let child: El<Int> = col().key("list").role(.listbox)
            .onA11yAction { s, key, action, _ in
                if action == .press {
                    s += 7
                    handledKeys.append(key)
                    return true
                }
                return false
            }
            .child(el().key("row-a").role(.option).label("Row A").size(80, 24))

        let lifted: El<ParentState> = child.liftHandlers(
            isValid: { true },
            get: { childState },
            set: { childState = $0 }
        )

        let rt = Runtime(state: ParentState(), viewport: Vec2(200, 100), systemDark: true) { _, _ in
            lifted
        }
        rt.frame(at: 0)
        #expect(rt.accessibilityAction("row-a", .press, at: 0.1))
        #expect(childState == 7)
        #expect(handledKeys == ["row-a"])
    }

    @Test("Playground resting timer wake runs due Play.after steps and stages keys without double polling")
    func playgroundRestingWakePollsOnceAndStagesKeys() throws {
        struct StoryState {
            var stepsRun: Int = 0
            var polls: Int = 0
            var scheduled: Bool = false
        }

        let story = Story<StoryState>(path: "Demo", { StoryState() }) { s, _ -> El<StoryState> in
            col().key("story-root").size(200, 100)
                .child(text("steps:\(s.stepsRun) polls:\(s.polls)"))
        }.poll { s, _, play in
            s.polls += 1
            if !s.scheduled {
                s.scheduled = true
                play.after(0.1) { st, p in
                    st.stepsRun += 1
                    p.press("k")
                }
            }
            return false
        }

        let host = PlaygroundHost<Int>()
            .enabled(true)
            .story(story)

        let rt = Runtime<Int>(
            state: 0,
            viewport: Vec2(400, 300),
            pixelScale: 1.0,
            systemDark: true,
            waker: Waker(),
            onKey: nil,
            view: { _, _ in col().size(400, 300) }
        )
        _ = try PlaygroundAttach.attach(
            runtime: rt,
            host: host,
            scenes: [:],
            sceneOrder: [],
            makeState: { 0 },
            open: "Demo",
            openRequested: true,
            variant: nil,
            windowed: false
        )
        // Frame 0 polls the story once, scheduling play.after(0.1).
        _ = rt.frame(at: 0.0)

        // Fire resting wake at t = 0.15s: Play.after(0.1) fires and stages Play.press("k").
        let woke = rt.pollPlaygroundRestingWake(at: 0.15)
        #expect(woke == true)
        #expect(rt.playgroundLive?.restingPolledAt == 0.15)
        #expect(!(rt.playgroundLive?.pendingRestingKeys.isEmpty ?? true))

        // Consuming at the same frame time drains staged keys without double-polling the story.
        rt.pollPlaygroundIfNeeded(at: 0.15)
        #expect(rt.playgroundLive?.restingPolledAt == nil)
        #expect(rt.playgroundLive?.pendingRestingKeys.isEmpty == true)
    }
}

// MARK: - 3. Tooling Wave 1B Parity

@Suite("Sync2921 Tooling Wave 1B Parity", .serialized)
struct Sync2921ToolingWave1BTests {
    @Test("toolingFlags metadata and RELAUNCH_DROPS / withoutRelaunchDrops")
    func toolingFlagsAndRelaunchDrops() {
        let flags = ToolingArgs.flags()
        let names = Set(flags.map(\.name))
        #expect(names.contains("--settle"))
        #expect(names.contains("--font-smoothing"))
        #expect(names.contains("--tree-at"))
        #expect(names.contains("--window-script"))
        #expect(names.contains("--whole-window"))
        #expect(toolingFlagsFor(devTooling: false).isEmpty)

        #expect(RELAUNCH_DROPS == ["--window-script", "--inspect-socket"])
        let stripped = withoutRelaunchDrops([
            "--theme", "dark",
            "--window-script", "run.json",
            "--size", "800x600",
            "--window-script=other.json",
            "--inspect-socket", "/tmp/rune-session",
            "--inspect-background", "--inspect-socket=-",
            "--settle",
        ])
        #expect(stripped == ["--theme", "dark", "--size", "800x600", "--settle"])
    }

    @Test("parseTreeAt, treeAtPath, parseFontSmoothing, and CLI flag validation")
    func parseTreeAtFontSmoothingAndValidation() throws {
        let parsed = try parseTreeAt("0, 0.5, mark:open+0.1")
        #expect(parsed == [.seconds(0.0), .seconds(0.5), .mark("open+0.1")])
        #expect(throws: ToolingError.self) { _ = try parseTreeAt("-1") }
        #expect(throws: ToolingError.self) { _ = try parseTreeAt("0,,1") }

        #expect(treeAtPath("/tmp/out/tree.json", index: 0) == "/tmp/out/tree.0.json")
        #expect(treeAtPath("/tmp/out/tree.json", index: 2) == "/tmp/out/tree.2.json")
        #expect(treeAtPath("/tmp/out/tree", index: 1) == "/tmp/out/tree.1.json")

        let modes: [(String, FontSmoothing)] = [
            ("on", .on), ("off", .off), ("windfoil", .windfoil),
            ("windfoil-chromium", .windfoilChromium), ("windfoil-rgb", .windfoilRgb),
            ("slug", .slug), ("hinted-gpu", .hintedGpu), ("hinted", .hinted),
            ("direct-write", .directWrite), ("clear-type", .clearType),
        ]
        for (raw, expected) in modes {
            #expect(try parseFontSmoothing(raw) == expected)
        }
        #expect(throws: ToolingError.self) { _ = try parseFontSmoothing("bogus") }

        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--tree-at", "0.1"])
        }
        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--window-script", "a.json", "--snap", "out.png"])
        }
        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--window-script", "a.json", "--script", "b.json"])
        }
    }

    @Test("parseScript supports power, close_request, quit_request, open_files, pointer-motion, file-dialog paths, drag to, and wait_s")
    func parseScriptWave1BEvents() throws {
        let json = """
        [
          {"t": 0.0, "power": "sleep"},
          {"t": 0.01, "power": "dark-wake"},
          {"t": 0.02, "power": "lock"},
          {"t": 0.03, "power": "unlock"},
          {"t": 0.04, "close_request": true},
          {"t": 0.05, "quit_request": true},
          {"t": 0.06, "open_files": ["/tmp/a.txt", "/tmp/b.txt"]},
          {"t": 0.07, "type": "pointer-motion", "dx": 5, "dy": -3},
          {"t": 0.08, "type": "file-dialog", "paths": ["/tmp/one.txt", "/tmp/two.txt"]},
          {"t": 0.09, "type": "click", "key": "async-btn", "wait_s": 0.5},
          {"t": 0.10, "type": "drag", "key": "src", "to": "dst", "dur": 0.05}
        ]
        """
        let steps = try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
        #expect(steps.contains { if case .power(.willSleep) = $0.action { true } else { false } })
        #expect(steps.contains { if case .power(.didWake(user: false)) = $0.action { true } else { false } })
        #expect(steps.contains { if case .power(.screenLocked) = $0.action { true } else { false } })
        #expect(steps.contains { if case .power(.screenUnlocked) = $0.action { true } else { false } })
        #expect(steps.contains { if case .closeRequest = $0.action { true } else { false } })
        #expect(steps.contains { if case .quitRequest = $0.action { true } else { false } })
        #expect(steps.contains { if case .openFiles(let u) = $0.action { u.count == 2 } else { false } })
        #expect(steps.contains { if case .pointerMotion(5, -3) = $0.action { true } else { false } })
        #expect(steps.contains { if case .fileDialogFiles(let u) = $0.action { u.count == 2 } else { false } })
        #expect(steps.contains { if case .awaitKey("async-btn", 0.5) = $0.action { true } else { false } })
        #expect(steps.contains { if case .toward("dst", _) = $0.position { true } else { false } })

        let badDrag = #"[{"t": 0.0, "type": "drag", "key": "a", "to": "b", "dx": 10}]"#
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(badDrag.utf8))
        }
        let badDialog = #"[{"t": 0.0, "type": "file-dialog", "path": "/a", "paths": ["/b"]}]"#
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(badDialog.utf8))
        }
        let badWait = #"[{"t": 0.0, "type": "click", "key": "a", "wait_s": -1}]"#
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(badWait.utf8))
        }
    }

    @Test("HeadlessRunner --tree-at, setTreeHook, --settle, enriched tree JSON, and Wave 1B lifecycle events")
    func headlessTreeAtHookSettleAndEnrichedJSON() throws {
        struct TestState {
            var powerEvents: [PowerEvent] = []
            var closeRequests: Int = 0
            var quitRequests: Int = 0
            var openedFiles: [URL] = []
            var lockDelta: Vec2 = .zero
            var secretEdit: TextEdit = TextEdit("hunter2")
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-sync2921-tree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tmpDir)
        }

        // Verify global setTreeHook / clearTreeHook / applyTreeHook directly without holding it across headless runs.
        var directTree: [String: Any] = [:]
        setTreeHook { t in t["directGlobalHook"] = true }
        applyTreeHook(&directTree)
        clearTreeHook()
        #expect((directTree["directGlobalHook"] as? Bool) == true)

        let treePath = tmpDir.appendingPathComponent("scene.json").path
        let script = """
        [
          {"t": 0.0, "type": "move", "key": "btn"},
          {"t": 0.02, "power": "sleep"},
          {"t": 0.03, "close_request": true},
          {"t": 0.04, "quit_request": true},
          {"t": 0.05, "open_files": ["/tmp/doc.md"]},
          {"t": 0.06, "type": "pointer-motion", "dx": 9, "dy": -4}
        ]
        """

        let hookRunsLock = NSLock()
        nonisolated(unsafe) var hookRuns = 0

        nonisolated(unsafe) var observedPower: [PowerEvent] = []
        nonisolated(unsafe) var observedCloseReq = 0
        nonisolated(unsafe) var observedQuitReq = 0
        nonisolated(unsafe) var observedOpenFiles: [URL] = []
        nonisolated(unsafe) var observedLockDelta = Vec2.zero

        let app = App<TestState>(
            "Wave1B Tooling",
            size: Vec2(400, 300),
            init: { TestState() },
            view: { _, _ -> El<TestState> in
                let button: El<TestState> = row().key("btn").size(120, 40)
                    .bg(Color(r: 0.2, g: 0.4, b: 0.8, a: 1))
                    .border(1.5, Color(r: 1.0, g: 0.5, b: 0.0, a: 1))
                    .rounded(8)
                    .layerOpacity(0.8)
                    .backdropBlur(6.0)
                    .shadow(Shadow(x: 0, y: 4, blur: 10, spread: 0, color: Color(r: 0, g: 0, b: 0, a: 0.5)))
                    .cursor(.pointer)
                    .pointerLock { (st: inout TestState, d: Vec2, _: inout Tx) in
                        st.lockDelta = d
                        observedLockDelta = d
                    }
                    .child(text("Go"))
                let secret: El<TestState> = textInput(key: "secret", \TestState.secretEdit)
                    .secure()
                    .size(180, 32)
                return col().key("root").size(400, 300).p(16).gap(8)
                    .child(button)
                    .child(secret)
            }
        )
        .fontSmoothing(.on)
        .settleReady { true }
        .onPower { s, ev, _ in
            s.powerEvents.append(ev)
            observedPower.append(ev)
        }
        .onCloseRequest { s, _ in
            s.closeRequests += 1
            observedCloseReq += 1
            return .defer
        }
        .onQuitRequest { s, _ in
            s.quitRequests += 1
            observedQuitReq += 1
            return .defer
        }
        .onOpenFiles { s, urls, _ in
            s.openedFiles.append(contentsOf: urls)
            observedOpenFiles.append(contentsOf: urls)
        }

        let args = try ToolingArgs.parseChecked([
            "--tree", treePath,
            "--tree-at", "0,0.05",
            "--at", "0.1",
            "--settle",
            "--font-smoothing", "off",
            "--script", script,
        ])
        let out = try withScopedTreeHook({ tree in
            hookRunsLock.lock()
            hookRuns += 1
            let n = hookRuns
            hookRunsLock.unlock()
            tree["customHostTag"] = "run-\(n)"
        }) {
            try HeadlessRunner.run(app, args: args)
        }

        #expect(out.treeAtPaths.count == 2)
        #expect(FileManager.default.fileExists(atPath: treePath))
        #expect(FileManager.default.fileExists(atPath: treeAtPath(treePath, index: 0)))
        #expect(FileManager.default.fileExists(atPath: treeAtPath(treePath, index: 1)))
        #expect(out.settleOutcome?.ready == true)
        #expect(out.settleOutcome?.timedOut == false)
        #expect(out.frameCpuP99Ms >= 0.0)

        let parsedTree = try JSONSerialization.jsonObject(with: out.treeJSON) as? [String: Any]
        let customTag = parsedTree?["customHostTag"] as? String
        #expect(customTag?.hasPrefix("run-") == true)
        let pointer = parsedTree?["pointer"] as? [String: Any]
        let pointerCursor = pointer?["cursor"] as? String
        #expect(pointerCursor == "pointer")
        let settleObj = parsedTree?["settle"] as? [String: Any]
        let settleReadyVal = settleObj?["ready"] as? Bool
        #expect(settleReadyVal == true)

        let els = parsedTree?["elements"] as? [[String: Any]] ?? []
        let btn = els.first { ($0["key"] as? String) == "btn" }
        #expect(btn != nil)
        #expect((btn?["layerOpacity"] as? Double) == 0.8)
        #expect((btn?["backdropBlur"] as? Double) == 6.0)
        #expect((btn?["radius"] as? Double) == 8.0)
        #expect((btn?["borderColor"] as? String) != nil)
        let shadows = btn?["shadows"] as? [[String: Any]]
        #expect(shadows?.count == 1)
        #expect((btn?["cursor"] as? String) == "pointer")

        let textEl = els.first { ($0["text"] as? String) == "Go" }
        #expect((textEl?["textStyle"] as? [String: Any]) != nil)

        let secretEl = els.first { ($0["key"] as? String) == "secret" }
        #expect((secretEl?["secure"] as? Bool) == true)
        #expect(secretEl?["caret"] == nil, "Secure input caret must be redacted from --tree")

        #expect(observedPower == [.willSleep])
        #expect(observedCloseReq == 1)
        #expect(observedQuitReq == 1)
        #expect(observedOpenFiles.map(\.path) == ["/tmp/doc.md"])
        #expect(observedLockDelta == Vec2(9, -4))
    }

    @Test("findShown returns clipped visible centre, rejects offscreen keys, and wait_s times out cleanly")
    func findShownAndAwaitKeyTimeout() throws {
        let rt = Runtime<Int>(
            state: 0,
            viewport: Vec2(200, 120),
            pixelScale: 1.0,
            systemDark: true,
            waker: Waker(),
            onKey: nil,
            view: { _, _ -> El<Int> in
                col().size(200, 120).child(
                    col().key("scroller").size(200, 100).scroll(ScrollSpec(stickBottom: false)).child(
                        col().wFull()
                            .child(el().key("tall").wFull().h(300).bg(.white))
                            .child(el().key("below").wFull().h(40).bg(.white))
                    )
                )
            }
        )
        _ = rt.frame(at: 0.0)

        let pt = try rt.findShown("tall")
        #expect(abs(pt.y - 50.0) < 2.0, "Expected clipped centre near y=50, got \(pt)")

        #expect(throws: ToolingError.self) {
            _ = try rt.findShown("below")
        }

        let spec = AppSpec<Int>(title: "Wait", size: Vec2(200, 100), state: 0) { _, _ -> El<Int> in
            col().size(200, 100)
        }
        var args = ToolingArgs()
        args.scriptArg = #"[{"t": 0.0, "type": "click", "key": "never", "wait_s": 0.03}]"#
        do {
            _ = try HeadlessRunner.run(spec, args: args)
            Issue.record("Expected awaitKey timeout error")
        } catch let err as ToolingError {
            #expect(err.localizedDescription.contains("never"))
            #expect(err.localizedDescription.contains("0.03"))
        }
    }

    @Test("Chrome RTL traffic-light mirroring, borderless clearance, and dynamic titlebar override")
    func chromeRTLBorderlessAndDynamicTitlebar() {
        let chrome = Chrome(fullSizeContent: true, trafficLights: (10, 8), dragRegions: true, borderless: false)
        let ltr = chrome.trafficLightRectsIn(width: 400, rtl: false)
        let rtl = chrome.trafficLightRectsIn(width: 400, rtl: true)
        #expect(ltr != nil && rtl != nil)
        if let ltr, let rtl {
            #expect(ltr[0][0] == 10.0)
            #expect(rtl[0][0] == 376.0)
            #expect(rtl[2][0] < rtl[0][0])
            let rtlZone = HeadlessRunner.trafficLightZone(rtl)
            #expect(rtlZone[0] < rtlZone[2])
            #expect(rtlZone[2] == 376.0 + Chrome.trafficLightSize + 4.0)
        }

        let borderless = Chrome.resolvedHeadless(base: chrome, titlebar: Titlebar(height: 38), borderless: true)
        #expect(borderless.trafficLightRectsIn(width: 400, rtl: false) == nil)
    }

    @Test("ToolingTraceWriter monotonic IDs, unmount pruning, hz updates, and background writer")
    func traceWriterMonotonicIdsPruningHzAndBackgroundWriter() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-sync2921-trace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let tracePath = tmpDir.appendingPathComponent("out.jsonl").path

        let rt = Runtime<Bool>(
            state: true,
            viewport: Vec2(300, 200),
            pixelScale: 1.0,
            systemDark: true,
            waker: Waker(),
            onKey: nil,
            view: { show, _ -> El<Bool> in
                if show {
                    return col().size(300, 200).child(el().key("badge").size(40, 20).bg(.white))
                }
                return col().size(300, 200)
            }
        )

        let writer = ToolingTraceWriter(path: tracePath, viewport: Vec2(300, 200), fps: 60.0, scale: 1.0, traceAll: false)
        try writer.enableBackgroundWriter()

        _ = rt.frame(at: 0.0)
        writer.frameTimed(runtime: rt, tMs: 0.0, cpuMs: 1.0, timing: TraceFrameTiming(hz: 60.0))

        rt.update(at: 1.0 / 60.0) { s, tx in s = false; tx.instant() }
        _ = rt.frame(at: 1.0 / 60.0)
        writer.frameTimed(runtime: rt, tMs: 16.67, cpuMs: 1.0, timing: TraceFrameTiming(hz: 120.0))

        rt.update(at: 2.0 / 60.0) { s, tx in s = true; tx.instant() }
        _ = rt.frame(at: 2.0 / 60.0)
        writer.frameTimed(runtime: rt, tMs: 33.33, cpuMs: 1.0, timing: TraceFrameTiming(hz: 120.0))

        try writer.finish()

        let text = try String(contentsOfFile: tracePath, encoding: .utf8)
        let lines = text.split(whereSeparator: \.isNewline).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        #expect(lines.count == 4)
        let meta0 = (lines[1]["m"] as? [[String: Any]])?.first
        let gone1 = lines[2]["g"] as? [Int]
        let meta2 = (lines[3]["m"] as? [[String: Any]])?.first
        let id0 = meta0?["id"] as? Int
        let id2 = meta2?["id"] as? Int
        #expect(id0 != nil && id2 != nil && id2! > id0!, "Remounted path must get a strictly newer monotonic ID")
        #expect(gone1 == [id0!])
        #expect((lines[2]["hz"] as? Double) == 120.0)
        #expect(lines[3]["hz"] == nil, "Unchanged hz should not be re-emitted")

        let traceWithHz = """
        {"type":"header","hz":60}
        {"t":0,"hz":120,"present_ms":10.0}
        {"t":16,"present_ms":25.0,"present_dt_ms":15.0}
        """
        let summary = TracePresentSummary.ofTrace(traceWithHz)
        #expect(summary?.hz == 120.0)
        #expect(summary?.missed == 1, "15 ms exceeds 1500/120 = 12.5 ms at settled 120 Hz")
    }

    @Test("Multi-window --html exports selected child window and propagates missing template errors")
    func multiWindowHTMLExportAndErrorPropagation() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-sync2921-html-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let htmlPath = tmpDir.appendingPathComponent("child.html").path
        let childSpec = AppWindowSpec<Int>(
            app: App<Int>("Child", size: Vec2(300, 200), init: { 0 }, view: { _, _ -> El<Int> in
                col().size(300, 200).child(text("Child Window Content"))
            }),
            key: "child"
        )
        var mainApp = App<Int>("Main", size: Vec2(300, 200), init: { 0 }, view: { _, _ -> El<Int> in
            col().size(300, 200).child(text("Main Window Content"))
        })
        _ = mainApp.window(childSpec)

        let args = try ToolingArgs.parseChecked(["--window", "child", "--html", htmlPath])
        _ = try HeadlessRunner.run(mainApp, args: args)
        let html = try String(contentsOfFile: htmlPath, encoding: .utf8)
        #expect(html.contains("Child Window Content"))
        #expect(!html.contains("Main Window Content"))

        let badArgs = try ToolingArgs.parseChecked([
            "--window", "child",
            "--html", tmpDir.appendingPathComponent("fail.html").path,
            "--html-template", tmpDir.appendingPathComponent("does-not-exist.html").path,
        ])
        #expect(throws: Error.self) {
            _ = try HeadlessRunner.run(mainApp, args: badArgs)
        }
    }

    @Test("InteractionGate ambientOtel, InteractionNames escaped segments, and InteractionTracker raw ThreadCpuMark")
    func interactionGateNamesAndCpuMark() {
        #expect(InteractionGate.wanted(perfEnv: "1", otelEnv: nil, headless: true, ambientOtel: false))
        #expect(!InteractionGate.wanted(perfEnv: nil, otelEnv: "http://127.0.0.1:4318", headless: false, ambientOtel: false))
        #expect(InteractionGate.wanted(perfEnv: nil, otelEnv: "http://127.0.0.1:4318", headless: false, ambientOtel: true))
        #expect(!InteractionGate.wanted(perfEnv: "0", otelEnv: "http://127.0.0.1:4318", headless: false, ambientOtel: true))

        #expect(InteractionNames.decodeKeySegment("#0") == nil)
        #expect(InteractionNames.decodeKeySegment("#12") == nil)
        #expect(InteractionNames.decodeKeySegment("#tag") == "#tag")
        #expect(InteractionNames.decodeKeySegment("#!a%2Fb") == "a/b")
        #expect(InteractionNames.decodeKeySegment("#!100%25") == "100%")
        #expect(InteractionNames.normalize(path: "#0/page/#!foo%2Fbar/#1/save", keep: 3) == "page/foo_bar/save")

        let tracker = InteractionTracker()
        let note = InteractionNote(
            route: tracker.names.fixed("home"),
            control: tracker.names.fixed("save"),
            action: "click",
            rank: 2
        )
        _ = tracker.frameBeginsWithMark(queued: true, nowNs: 1_000_000, mark: { ThreadCpuMark(nanoseconds: 5_000_000) })
        tracker.noted(note: note, arrivedNs: 1_000_000, startedNs: 1_000_000, handlerMs: 1.0)
        _ = tracker.frameBeginsWithMark(queued: true, nowNs: 2_000_000, mark: { ThreadCpuMark(nanoseconds: 99_000_000) })
        _ = tracker.builtWithMark(
            shaped: 1,
            nodes: 10,
            nowNs: 31_000_000,
            since: { mark in mark.nanoseconds == 5_000_000 ? 2_000_000.0 : nil }
        )
        let fin = tracker.finish(submittedNs: 31_000_000, presentsAtNs: 31_000_000, slowMs: 16.0, overloaded: false)
        #expect(fin?.cpuMs == 2.0)
        #expect(fin?.cause == .blocked, "2 ms CPU in 30 ms wall work should classify as blocked")
    }

    @Test("PerfWarn FakeStallClock, no CPU reading stays quiet, CommitMeter viewCommits, and new warnings")
    func perfWarnFakeClockCommitMeterAndNewWarnings() {
        #expect(PerfWarn.enabledFor(nil) == true)
        #expect(PerfWarn.enabledFor("1") == true)
        #expect(PerfWarn.enabledFor("0") == false)

        let fakeClock = PerfWarn.FakeStallClockBox()
        let testLog = PerfWarn.WarningLog()
        PerfWarn.$testLog.withValue(testLog) {
            PerfWarn.$fakeStallClock.withValue(fakeClock) {
                for _ in 0..<2 {
                    let s = PerfWarn.Stall.start()
                    fakeClock.advance(wallMs: 30.0, cpuMs: 0.0, waitMs: 0.0)
                    s.end { (site: "test-blocked", name: "`poll`") }
                }
                let blockedLog = PerfWarn.takeTestLog()
                #expect(blockedLog.count == 1)
                #expect(blockedLog[0].contains("`poll` blocked "))

                let comp = PerfWarn.Stall.start()
                fakeClock.advance(wallMs: 30.0, cpuMs: 30.0, waitMs: 0.0)
                comp.end { (site: "test-compute", name: "`poll`") }
                #expect(PerfWarn.takeTestLog().isEmpty)

                let noCpu = PerfWarn.Stall.start()
                fakeClock.advanceWithoutCpu(wallMs: 25.0)
                noCpu.end { (site: "test-no-cpu", name: "`poll`") }
                #expect(PerfWarn.takeTestLog().isEmpty)

                PerfWarn.revealSelectedOnVirtualRows(path: "/0/vr", site: "test.swift:10")
                PerfWarn.virtualRowsAppendBroken(path: "/0/ap", site: "test.swift:20", index: 3, expected: "r3", actual: "r9")
                PerfWarn.memoKeyReplaced(id: "m", existing: "inner", site: "test.swift:30")
                PerfWarn.memoIdReused(id: "m", site: "test.swift:30")
                PerfWarn.pollRoundCap(rounds: 4)
                let newWarnings = PerfWarn.takeTestLog()
                #expect(newWarnings.count == 5)
                #expect(newWarnings.contains { $0.contains("reveal_selected") && $0.contains("virtual_selected_row") })
                #expect(newWarnings.contains { $0.contains("append-only virtual list") && $0.contains("virtual_rows_version") })
                #expect(newWarnings.contains { $0.contains("already used in this build") })
                #expect(newWarnings.contains { $0.contains("MAX_POLL_ROUNDS (4)") })

                let meter = CommitMeter()
                #expect(meter.viewCommits == 0)
                meter.viewCommit()
                #expect(meter.viewCommits == 1)
                for _ in 0..<CommitMeter.commitsThreshold {
                    meter.read(key: LayoutReadConstants.windowKey(LayoutReadConstants.scopedKey("panel", "row")), at: "view.swift:12")
                    meter.frameEnds(scrolling: true, committed: true)
                }
                let scrollLog = PerfWarn.takeTestLog()
                #expect(scrollLog.count == 1)
                #expect(scrollLog[0].contains("Cx::window_layout_in"))
                #expect(scrollLog[0].contains("\"row\" in \"panel\""))
            }
        }

        _ = PerfRunQ.takeProbeCalls()
        let fast = PerfWarn.Stall.start()
        fast.end { (site: "fast-no-probe", name: "`update`") }
        #expect(PerfRunQ.takeProbeCalls() == 0)

        #if os(macOS)
        let age = PerfLaunch.processAge()
        #expect(age != nil && age! >= 0.0)
        #endif
    }

    @Test("VirtualDesktop --tree-at, setTreeHook, ResizeAnchor pinning, and lifecycle events")
    func virtualDesktopWave1BParity() throws {
        let bottomPinned = DesktopWindow<Int>.anchoredFrame(
            from: [200, 700, 400, 90],
            toSize: (400, 250),
            anchor: .bottom,
            scale: 2.0
        )
        #expect(bottomPinned == [200, 540, 400, 250])
        #expect(bottomPinned[1] + bottomPinned[3] == 790)

        let topRightPinned = DesktopWindow<Int>.anchoredFrame(
            from: [200, 660, 400, 130],
            toSize: (300, 130),
            anchor: .topRight,
            scale: 1.0
        )
        #expect(topRightPinned == [300, 660, 300, 130])

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-sync2921-desk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tmpDir)
        }
        let treePath = tmpDir.appendingPathComponent("desk.json").path

        nonisolated(unsafe) var sawPower = false
        nonisolated(unsafe) var sawCloseDefer = false
        let app = App<Int>("DeskWin", size: Vec2(200, 140), init: { 0 }, view: { _, _ -> El<Int> in
            col().key("card").size(200, 140).bg(.white)
        })
        .onPower { _, _, _ in sawPower = true }
        .onCloseRequest { _, _ in
            sawCloseDefer = true
            return .defer
        }

        let member = DesktopWindow(key: "main", app: app, scale: 1.0, dark: true, isMain: true)
        let desktop = VirtualDesktop(displays: [VirtualDisplay(id: 1, frame: [0, 0, 400, 300], scale: 1.0, primary: true)])
        let backdrop = [UInt8](repeating: 32, count: 400 * 300 * 4)

        var args = try ToolingArgs.parseChecked([
            "--tree", treePath,
            "--tree-at", "0",
            "--at", "0.05",
            "--scale", "1",
            "--script", #"[{"t": 0.01, "power": "wake"}, {"t": 0.02, "close_request": true}]"#,
        ])
        args.forceCPU = true
        let out = try withScopedTreeHook({ tree in
            tree["desktopHooked"] = true
        }) {
            try VirtualDesk.runHeadlessDesktop(
                members: [member],
                args: args,
                options: RunOptions(),
                desktop: desktop,
                backdropRGBA: backdrop,
                width: 400,
                height: 300
            )
        }

        #expect(sawPower == true)
        #expect(sawCloseDefer == true)
        #expect(member.visible == true, "CloseResponse.defer must keep desktop window open")
        #expect(out.treeAtPaths.count == 1)
        #expect(FileManager.default.fileExists(atPath: treeAtPath(treePath, index: 0)))

        let obj = try JSONSerialization.jsonObject(with: out.treeJSON) as? [String: Any]
        let hookedVal = obj?["desktopHooked"] as? Bool
        #expect(hookedVal == true)
        let windowsArr = obj?["windows"] as? [[String: Any]]
        #expect(windowsArr?.count == 1)
    }

    @Test("treeAtPath preserves relative paths, multi-file fileDialogFiles resolves tx.openFiles, and ToolingTraceWriter flushes on deinit")
    func relativeTreeAtPathOpenFilesAndTraceFlush() throws {
        // Relative paths stay relative (never rewritten to leading `/`).
        #expect(treeAtPath("out/tree.json", index: 0) == "out/tree.0.json")
        #expect(treeAtPath("tree.json", index: 2) == "tree.2.json")
        #expect(treeAtPath(".json", index: 0) == ".json.0.json")
        #expect(treeAtPath("/tmp/snap", index: 1) == "/tmp/snap.1.json")

        // Multi-file Tx.openFiles resolution via Tooling headless script + VirtualDesktop.
        struct FileState {
            var picked: [[String]] = []
            var cancelled = 0
        }
        let app = App<FileState>("FilesApp", size: Vec2(200, 120), init: { FileState() }, view: { _, _ -> El<FileState> in
            col().key("root").size(200, 120).children([
                el().key("open-btn").role(.button).size(100, 40).onClick { _, tx in
                    tx.openFiles(FileDialogOptions()) { (st: inout FileState, result: FileDialogFilesResult, _: inout Tx) in
                        if case .success(let paths) = result {
                            if let paths {
                                st.picked.append(paths)
                            } else {
                                st.cancelled += 1
                            }
                        }
                    }
                },
            ])
        })

        // Direct VirtualDesktop multi-file dialog check
        let win = DesktopWindow<FileState>(key: "files", app: app, scale: 1.0, dark: true, isMain: true)
        _ = win.runtime.frame(at: 0)
        #expect(!win.isFileDialogOpen())
        win.runtime.pointerDown(at: Vec2(20, 20), at: 0.05)
        win.runtime.pointerUp(at: Vec2(20, 20), at: 0.06)
        _ = win.runtime.frame(at: 0.07)
        #expect(win.isFileDialogOpen())
        try win.resolveFileDialogFiles([URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b.txt")])
        #expect(!win.isFileDialogOpen())
        #expect(win.runtime.state.picked == [["/tmp/a.txt", "/tmp/b.txt"]])

        // Cancel path
        win.runtime.pointerDown(at: Vec2(20, 20), at: 0.1)
        win.runtime.pointerUp(at: Vec2(20, 20), at: 0.11)
        _ = win.runtime.frame(at: 0.12)
        try win.resolveFileDialogFiles(nil)
        #expect(win.runtime.state.cancelled == 1)

        // Headless Tooling script `file_dialog_files` + huge `await_key` timeout does not overflow UInt64.
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-sync2921-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        nonisolated(unsafe) var scriptPicked: [[String]] = []
        let scriptApp = App<FileState>("ScriptFiles", size: Vec2(200, 120), init: { FileState() }, view: { _, _ -> El<FileState> in
            col().key("root").size(200, 120).child(
                el().key("open-btn").role(.button).size(100, 40).onClick { _, tx in
                    tx.openFiles(FileDialogOptions()) { (st: inout FileState, result: FileDialogFilesResult, _: inout Tx) in
                        if case .success(let paths?) = result {
                            st.picked.append(paths)
                            scriptPicked.append(paths)
                        }
                    }
                }
            )
        })
        let tracePath = tmpDir.appendingPathComponent("trace.jsonl").path
        var args = try ToolingArgs.parseChecked([
            "--at", "0.2",
            "--scale", "1",
            "--trace", tracePath,
            "--script", #"[{"t":0.01,"type":"click","key":"open-btn","hold":0.01},{"t":0.08,"type":"file-dialog","paths":["/tmp/x.txt","/tmp/y.txt"]},{"t":0.12,"type":"move","key":"root","wait_s":86400}]"#,
        ])
        args.forceCPU = true
        _ = try HeadlessRunner.run(scriptApp, args: args)
        #expect(scriptPicked == [["/tmp/x.txt", "/tmp/y.txt"]])
        let traceData = try Data(contentsOf: URL(fileURLWithPath: tracePath))
        #expect(!traceData.isEmpty)
    }
}
