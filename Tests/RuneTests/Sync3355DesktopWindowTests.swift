import Foundation
import Testing
@testable import Rune
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

/// Upstream sync 1f3a96306..dc55e616e — S3 desktop window/macOS parity (`657ec3e90`,
/// `067559462`, `5d76e94d1`, `2a85fdc73`, `0ce170aca`).
@Suite("Upstream sync 1f3a96306..dc55e616e desktop window & macOS parity", .serialized)
@MainActor
struct Sync3355DesktopWindowTests {
    // MARK: - 657ec3e90 macOS launch order

    @Test func defaultsToPlainLaunchForBothBundlesAndBareExecutables() {
        // Plain main-thread launch is the default even for bundled `.app` apps.
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, plainEnv: false, parallelEnv: false))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, plainEnv: false, parallelEnv: false))
        // `RUNE_LAUNCH_PARALLEL` opts bundled `.app` launches back in, never bare executables.
        #expect(MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, plainEnv: false, parallelEnv: true))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, plainEnv: false, parallelEnv: true))
        // `RUNE_LAUNCH_PLAIN` always wins over `RUNE_LAUNCH_PARALLEL`.
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, plainEnv: true, parallelEnv: false))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: true, plainEnv: true, parallelEnv: true))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, plainEnv: true, parallelEnv: false))
        #expect(!MacOSLaunchPolicy.shouldParallelLaunch(isBundled: false, plainEnv: true, parallelEnv: true))
        #expect(MacOSLaunchPolicy.parallelLaunchEnvVar == "RUNE_LAUNCH_PARALLEL")
    }

    @Test func defaultsToPostLaunchWindowCreationForAllApps() {
        // Standard `applicationDidFinishLaunching:` order is the default for regular and accessory apps.
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: false, afterLaunchEnv: false, beforeLaunchEnv: false))
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: true, afterLaunchEnv: false, beforeLaunchEnv: false))
        // `RUNE_WINDOW_BEFORE_LAUNCH` opts non-accessory apps back into early init.
        #expect(MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: false, afterLaunchEnv: false, beforeLaunchEnv: true))
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: true, afterLaunchEnv: false, beforeLaunchEnv: true))
        // `RUNE_WINDOW_AFTER_LAUNCH` always keeps post-launch order.
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: false, afterLaunchEnv: true, beforeLaunchEnv: false))
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: false, afterLaunchEnv: true, beforeLaunchEnv: true))
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: true, afterLaunchEnv: true, beforeLaunchEnv: false))
        #expect(!MacOSLaunchPolicy.shouldInitBeforeFinishLaunching(accessory: true, afterLaunchEnv: true, beforeLaunchEnv: true))
    }

    #if os(macOS) && canImport(AppKit)
    @Test func launchShowGateRunsImmediatelyWhenRequestedOrAlreadyLaunched() {
        let gate = MacOSLaunchShowGate()
        var ran: [String] = []
        gate.schedule(beforeFinishLaunching: true) { ran.append("before") }
        #expect(ran == ["before"])
        gate.schedule(beforeFinishLaunching: false) { ran.append("after") }
        if NSRunningApplication.current.isFinishedLaunching {
            #expect(ran == ["before", "after"])
            #expect(gate.pendingCount == 0)
        } else {
            #expect(ran == ["before"])
            #expect(gate.pendingCount == 1)
            gate.fire()
            #expect(ran == ["before", "after"])
        }
        gate.fire()
        #expect(ran == ["before", "after"], "fire runs queued work exactly once")
    }
    #endif

    // MARK: - 067559462 / 5d76e94d1 restorable state

    @Test func macWindowOptionsRestorableStateNormalizesAndSurvivesCopies() {
        let defaults = MacWindowOptions()
        #expect(defaults.restorableState == nil)
        #expect(!defaults.hasRestorableState)

        let empty = MacWindowOptions().restorableState([])
        #expect(empty.restorableState == nil)
        #expect(!empty.hasRestorableState)

        let payload: [UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74]
        let configured = MacWindowOptions().restorableState(payload)
        #expect(configured.restorableState == payload)
        #expect(configured.hasRestorableState)

        let overlaid = configured.shadow(false).level(3)
        #expect(overlaid.restorableState == payload)

        let cleared = configured.restorableState([])
        #expect(cleared.restorableState == nil)
        #expect(!cleared.hasRestorableState)

        // Round-trips through Codable (MacWindowOptions persists in window specs).
        let data = try? JSONEncoder().encode(configured)
        let decoded = data.flatMap { try? JSONDecoder().decode(MacWindowOptions.self, from: $0) }
        #expect(decoded?.restorableState == payload)
    }

    @Test func macosDefersInitialShowOnlyForOrdinaryWindowsWithRestorableState() {
        #expect(!MacOSRestorableStatePlan.defersInitialShow(nonactivatingPanel: false, hasRestorableState: false))
        #expect(MacOSRestorableStatePlan.defersInitialShow(nonactivatingPanel: false, hasRestorableState: true))
        #expect(!MacOSRestorableStatePlan.defersInitialShow(nonactivatingPanel: true, hasRestorableState: false))
        #expect(!MacOSRestorableStatePlan.defersInitialShow(nonactivatingPanel: true, hasRestorableState: true))
    }

    @Test func windowHandleRestorableStateIsNilWithoutANativeWindow() {
        let handle = WindowHandle(key: "notes")
        #expect(handle.restorableState() == nil)
    }

    #if os(macOS) && canImport(AppKit)
    private final class FakeWindow: MacOSRestorableTarget {
        var restorableFrame: NSRect
        var restorableContentMinSize: NSSize
        var restorableContentMaxSize: NSSize
        var restorableTitle: String
        var restorableLevel: Int
        var restorableAlphaValue: CGFloat
        var restorableCollectionBehavior: UInt
        var workspaceID: String?
        var sawUnencodable = false
        var restoreCalls = 0

        init(
            frame: NSRect, min: NSSize, max: NSSize, title: String, level: Int,
            alpha: CGFloat, behavior: UInt, workspaceID: String?
        ) {
            restorableFrame = frame
            restorableContentMinSize = min
            restorableContentMaxSize = max
            restorableTitle = title
            restorableLevel = level
            restorableAlphaValue = alpha
            restorableCollectionBehavior = behavior
            self.workspaceID = workspaceID
        }

        func encodeRestorableState(into coder: NSCoder) {
            if let workspaceID {
                coder.encode(workspaceID as NSString, forKey: "NSWindowWorkspaceID")
            }
            // Plain `NSObject` does not implement `NSCoding`; the archiver delegate must skip it
            // cleanly instead of raising `NSInvalidArgumentException`.
            coder.encode(NSObject(), forKey: "RuneUnencodableObject")
        }

        func restoreRestorableState(from coder: NSCoder) {
            restoreCalls += 1
            workspaceID = coder.decodeObject(of: NSString.self, forKey: "NSWindowWorkspaceID") as String?
            // A delegate-substituted `nil` encodes `$null`: decoding returns nil with no coder error.
            let skipped = coder.decodeObject(of: NSString.self, forKey: "RuneUnencodableObject")
            sawUnencodable = skipped != nil || coder.error != nil
            // Simulate AppKit overwriting geometry and properties during `restoreStateWithCoder:`.
            restorableFrame = NSRect(x: -5000, y: -5000, width: 200, height: 150)
            restorableContentMinSize = NSSize(width: 10, height: 10)
            restorableContentMaxSize = NSSize(width: 500, height: 500)
            restorableTitle = "Stale Archived Title"
            restorableLevel = 99
            restorableAlphaValue = 0.25
            restorableCollectionBehavior = 1 << 9
        }
    }

    @Test func archiveAndRestoreRoundTripsStateAndReappliesExplicitBounds() throws {
        let source = FakeWindow(
            frame: NSRect(x: 100, y: 200, width: 900, height: 600),
            min: NSSize(width: 320, height: 240), max: NSSize(width: 1920, height: 1080),
            title: "Source Window", level: 0, alpha: 1.0, behavior: 0, workspaceID: "space-uuid-2"
        )
        let bytes = try #require(MacOSRestorableState.capture(source))
        #expect(!bytes.isEmpty)

        let explicitFrame = NSRect(x: 40, y: 80, width: 1280, height: 720)
        let explicitMin = NSSize(width: 420, height: 400)
        let explicitMax = NSSize(width: 2560, height: 1440)
        let explicitBehavior: UInt = 1 << 4
        let target = FakeWindow(
            frame: explicitFrame, min: explicitMin, max: explicitMax, title: "Explicit Title",
            level: 3, alpha: 0.9, behavior: explicitBehavior, workspaceID: nil
        )

        #expect(MacOSRestorableState.restore(target, bytes: bytes))
        #expect(target.restoreCalls == 1)
        #expect(target.workspaceID == "space-uuid-2")
        #expect(!target.sawUnencodable, "non-NSCoding objects must encode as nil and decode cleanly")
        // Explicit bounds and window properties win over archived geometry.
        #expect(target.restorableFrame == explicitFrame)
        #expect(target.restorableContentMinSize == explicitMin)
        #expect(target.restorableContentMaxSize == explicitMax)
        #expect(target.restorableTitle == "Explicit Title")
        #expect(target.restorableLevel == 3)
        #expect(target.restorableAlphaValue.bitPattern == CGFloat(0.9).bitPattern)
        #expect(target.restorableCollectionBehavior == explicitBehavior)
    }

    @Test func restoreIgnoresEmptyCorruptAndTruncatedBytes() throws {
        let source = FakeWindow(
            frame: NSRect(x: 10, y: 20, width: 800, height: 600),
            min: NSSize(width: 300, height: 200), max: NSSize(width: 1600, height: 1200),
            title: "Source", level: 0, alpha: 1.0, behavior: 0, workspaceID: "space-uuid-3"
        )
        let valid = try #require(MacOSRestorableState.capture(source))
        let truncated = Array(valid[..<(valid.count / 2)])

        let expectedFrame = NSRect(x: 120, y: 140, width: 640, height: 480)
        let target = FakeWindow(
            frame: expectedFrame, min: NSSize(width: 420, height: 400), max: NSSize(width: 2000, height: 1500),
            title: "Untouched", level: 0, alpha: 1.0, behavior: 0, workspaceID: nil
        )
        for bad in [[], Array("not an NSKeyedArchiver blob".utf8), [UInt8](repeating: 0, count: 32), truncated] {
            #expect(!MacOSRestorableState.restore(target, bytes: bad))
        }
        #expect(target.restoreCalls == 0)
        #expect(target.restorableFrame == expectedFrame)
        #expect(target.restorableTitle == "Untouched")
        #expect(target.workspaceID == nil)
    }

    @Test func archiverFilterAcceptsSecureCodingAndRejectsPlainNSObjectAndResponders() {
        #expect(MacOSRestorableState.shouldEncodeObject(NSString(string: "space-uuid-1"), requiresSecureCoding: true))
        #expect(!MacOSRestorableState.shouldEncodeObject(NSObject(), requiresSecureCoding: true))
        #expect(!MacOSRestorableState.shouldEncodeObject(NSView(), requiresSecureCoding: true))
        #expect(!MacOSRestorableState.shouldEncodeObject(NSResponder(), requiresSecureCoding: false))
    }
    #endif

    // MARK: - 2a85fdc73 aspect-preserving resize clamp

    private let noMin: (Float, Float) = (0, 0)
    private let screen: [Float] = [0, 33, 1728, 1084]

    @Test func targetWithoutAspectKeepsPerAxisClamp() {
        let window: [Float] = [100, 200, 400, 300]
        #expect(WindowFrame.target(current: window, outer: (400, 632), center: false, visible: screen, anchor: .topLeft, aspect: nil) == [100, 200, 400, 632])
        #expect(WindowFrame.target(current: window, outer: (400, 2000), center: false, visible: screen, anchor: .topLeft, aspect: nil) == [100, 33, 400, 1084])
        #expect(WindowFrame.clampOuterToVisible(outer: (900, 700), minOuter: (320, 240), visibleSize: (0, 0), aspect: nil) == (900, 700))
    }

    @Test func aspectRatioClampScalesPortraitRequestIntoUsableArea() {
        let aspect = WindowAspectConstraint(ratio: (9, 19.5), chrome: (0, 0))
        let (w, h) = WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: (200, 200), visibleSize: (1728, 1084), aspect: aspect)
        let expectedW = Float(1084.0 * 9.0 / 19.5)
        #expect(h == 1084)
        #expect(abs(w - expectedW) < 1e-3)

        let centered = WindowFrame.target(
            current: [100, 200, 400, 300], outer: (900, 1950), minOuter: (200, 200),
            center: true, visible: screen, anchor: .topLeft, aspect: aspect
        )
        #expect(centered[1] == 33)
        #expect(centered[3] == 1084)
        #expect(abs(centered[2] - expectedW) < 1e-3)
        #expect(centered[0] == ((1728 - centered[2]) / 2).rounded(.down))
    }

    @Test func aspectRatioClampHandlesLandscapeAndBothAxesOverflow() {
        let wide = WindowAspectConstraint(ratio: (16, 9), chrome: (0, 0))
        #expect(WindowFrame.clampOuterToVisible(outer: (2400, 1350), minOuter: (320, 240), visibleSize: (1728, 1084), aspect: wide) == (1728, 972))
        #expect(WindowFrame.clampOuterToVisible(outer: (3200, 1800), minOuter: (320, 240), visibleSize: (1200, 900), aspect: wide) == (1200, 675))

        let tall = WindowAspectConstraint(ratio: (9, 19.5), chrome: (0, 0))
        let (w, h) = WindowFrame.clampOuterToVisible(outer: (1800, 3900), minOuter: (200, 200), visibleSize: (1200, 900), aspect: tall)
        let expectedW = Float(900.0 * 9.0 / 19.5)
        #expect(h == 900)
        #expect(abs(w - expectedW) < 1e-3)
        #expect(abs((w / h) - Float(9.0 / 19.5)) < 1e-5)
    }

    @Test func aspectRatioClampPreservesContentRatioWithChromeDelta() {
        // macOS standard 28pt titlebar.
        let mac = WindowAspectConstraint(ratio: (9, 19.5), chrome: (0, 28))
        let (ow, oh) = WindowFrame.clampOuterToVisible(outer: (900, 1978), minOuter: (200, 228), visibleSize: (1728, 1084), aspect: mac)
        #expect(oh == 1084)
        let (cw, ch) = (ow, oh - 28)
        #expect(ch == 1056)
        #expect(abs((cw / ch) - Float(9.0 / 19.5)) < 1e-5)

        // Win32 standard frame (16px horizontal, 39px vertical).
        let win = WindowAspectConstraint(ratio: (16, 9), chrome: (16, 39))
        let (ww, wh) = WindowFrame.clampOuterToVisible(outer: (3216, 1839), minOuter: (336, 279), visibleSize: (1200, 900), aspect: win)
        #expect(ww == 1200 && wh == 705)
        #expect(abs(((ww - 16) / (wh - 39)) - Float(16.0 / 9.0)) < 1e-5)
    }

    @Test func aspectRatioClampNeverViolatesMinSizeAndLeavesFittingRequestsAlone() {
        let aspect = WindowAspectConstraint(ratio: (9, 19.5), chrome: (0, 0))
        let (w, h) = WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: (200, 200), visibleSize: (1728, 1084), aspect: aspect)
        #expect(w >= 200 && h >= 200 && w <= 1728 && h <= 1084)
        #expect(abs((w / h) - Float(9.0 / 19.5)) < 1e-5)

        #expect(WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: (600, 600), visibleSize: (1728, 1084), aspect: aspect) == (600, 1084))
        #expect(WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: (600, 520), visibleSize: (500, 400), aspect: aspect) == (600, 520))
        #expect(WindowFrame.clampOuterToVisible(outer: (360, 780), minOuter: (200, 200), visibleSize: (1728, 1084), aspect: aspect) == (360, 780))
        #expect(WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: (200, 200), visibleSize: (0, 0), aspect: aspect) == (900, 1950))

        #expect(WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: noMin, visibleSize: (1728, 1084), aspect: nil) == (900, 1084))
        for bad: (Float, Float) in [(0, 19.5), (-9, 19.5), (.nan, 1), (.infinity, 1)] {
            let invalid = WindowAspectConstraint(ratio: bad, chrome: (0, 0))
            #expect(WindowFrame.clampOuterToVisible(outer: (900, 1950), minOuter: noMin, visibleSize: (1728, 1084), aspect: invalid) == (900, 1084))
        }
    }

    @Test func win32PlanWindowPosPreservesContentRatioWithNonClientBorders() {
        // Standard Win32 frame (16 px horizontal, 39 px vertical) on a 1920x1040 work area.
        let aspect = WindowAspectConstraint(ratio: (9, 19.5), chrome: (16, 39))
        let plan = Win32Placement.planWindowPos(
            current: [100, 100, 376, 819],
            outer: (916, 1989), // 900x1950 content + borders
            minOuter: (216, 239),
            center: false,
            visible: [0, 0, 1920, 1040],
            anchor: .topLeft,
            aspect: aspect
        )
        #expect(plan.cy == 1040, "outer height clamps to rcWork")
        let cw = Float(plan.cx - 16)
        let ch = Float(plan.cy - 39)
        #expect(ch == 1001)
        #expect(cw == Float((1001.0 * 9.0 / 19.5).rounded()))
        #expect(abs((cw / ch) - Float(9.0 / 19.5)) < 2e-3)

        // Without an aspect constraint the per-axis clamp is unchanged.
        let plain = Win32Placement.planWindowPos(
            current: [100, 100, 376, 819], outer: (916, 1989), minOuter: (216, 239),
            center: false, visible: [0, 0, 1920, 1040], anchor: .topLeft
        )
        #expect(plain.cx == 916 && plain.cy == 1040)
    }

    @Test func clampSizeWithAspectScalesAgainstMaxSizeWithoutViolatingMin() {
        let (w, h) = WindowFrame.clampSizeWithAspect((900, 1950), min: (200, 200), max: (1728, 1084), aspectRatio: (9, 19.5))
        #expect(h == 1084)
        #expect(abs((w / h) - Float(9.0 / 19.5)) < 1e-5)
        #expect(WindowFrame.clampSizeWithAspect((900, 1950), min: (200, 200), max: (1728, 1084), aspectRatio: nil) == (900, 1084))
    }

    // MARK: - 51014376e desktop dev_state handoff

    private func tempStatePath(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-dev-state-\(label)-\(UUID().uuidString)")
            .appendingPathComponent("state.bin")
    }

    @Test func desktopBundleRoundTripsAndEnforcesIntegrityAndSizeCap() throws {
        let entries: [(key: String, payload: [UInt8])] = [
            ("main", Array("page=2;draft=hello".utf8)),
            ("empty", []),
            ("inspector", [0, 1, 2, 255]),
        ]
        let encoded = try #require(DevState.encodeDesktopBundle(entries))
        let decoded = try #require(DevState.decodeDesktopBundle(encoded))
        #expect(decoded.map(\.key) == ["main", "empty", "inspector"])
        #expect(decoded.map(\.payload) == [Array("page=2;draft=hello".utf8), [], [0, 1, 2, 255]])
        #expect(Array(encoded[0..<8]) == Array("RNDS0001".utf8))

        let exact = [UInt8](repeating: 0xA5, count: DevState.maxRawBytes)
        let encodedExact = try #require(DevState.encodeDesktopBundle([("main", exact)]))
        #expect(encodedExact.count <= DevState.desktopMaxFileBytes)
        let decodedExact = try #require(DevState.decodeDesktopBundle(encodedExact))
        #expect(decodedExact.count == 1 && decodedExact[0].payload.count == DevState.maxRawBytes)

        #expect(DevState.encodeDesktopBundle([("main", [UInt8](repeating: 0xA5, count: DevState.maxRawBytes + 1))]) == nil)
        #expect(DevState.encodeDesktopBundle([]) == nil)
        #expect(DevState.encodeDesktopBundle([("", Array("x".utf8))]) == nil)

        var badMagic = encoded
        badMagic[0] ^= 0x01
        #expect(DevState.decodeDesktopBundle(badMagic) == nil)
        var badHash = encoded
        badHash[badHash.count - 1] ^= 0x80
        #expect(DevState.decodeDesktopBundle(badHash) == nil)
        var trailing = encoded
        trailing.append(0)
        #expect(DevState.decodeDesktopBundle(trailing) == nil)
    }

    @Test func parseEnvHelpersIgnoreAbsentEmptyAndNonLoopbackValues() {
        #expect(DevState.parseSnapshotPath(nil) == nil)
        #expect(DevState.parseSnapshotPath("") == nil)
        #expect(DevState.parseSnapshotPath("state.bin")?.lastPathComponent == "state.bin")

        #expect(DevState.parseControlAddr(nil) == nil)
        #expect(DevState.parseControlAddr("") == nil)
        #expect(DevState.parseControlAddr("not-an-addr") == nil)
        #expect(DevState.parseControlAddr("192.0.2.10:18744") == nil, "non-loopback control addresses must be rejected")
        let v4 = DevState.parseControlAddr("127.0.0.1:18744")
        #expect(v4?.host == "127.0.0.1" && v4?.port == 18744)
        let v6 = DevState.parseControlAddr("[::1]:18744")
        #expect(v6?.host == "::1" && v6?.port == 18744)
    }

    @Test func writeAndTakeSnapshotFileRoundTripsAndConsumesOnce() {
        let path = tempStatePath("roundtrip")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        #expect(DevState.takeSnapshotFile(at: path).isEmpty)
        #expect(DevState.writeSnapshotFile(at: path, entries: [
            ("main", Array("page=2;draft=hello".utf8)),
            ("inspector", Array("open=1".utf8)),
        ]))
        #expect(FileManager.default.fileExists(atPath: path.path))
        let first = DevState.takeSnapshotFile(at: path)
        #expect(first["main"] == Array("page=2;draft=hello".utf8))
        #expect(first["inspector"] == Array("open=1".utf8))
        #expect(!FileManager.default.fileExists(atPath: path.path), "snapshot file must be consumed once on startup")
        #expect(DevState.takeSnapshotFile(at: path).isEmpty)
    }

    @Test func takeSnapshotFileIgnoresAndRemovesCorruptTruncatedAndOversizedFiles() throws {
        let path = tempStatePath("corrupt")
        let dir = path.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fm = FileManager.default

        try Data("not a valid rune dev state file".utf8).write(to: path)
        #expect(DevState.takeSnapshotFile(at: path).isEmpty)
        #expect(!fm.fileExists(atPath: path.path))

        #expect(DevState.writeSnapshotFile(at: path, entries: [("main", Array("payload".utf8))]))
        var bytes = try [UInt8](Data(contentsOf: path))
        bytes[bytes.count - 1] ^= 0xFF
        try Data(bytes).write(to: path)
        #expect(DevState.takeSnapshotFile(at: path).isEmpty)
        #expect(!fm.fileExists(atPath: path.path))

        #expect(DevState.writeSnapshotFile(at: path, entries: [("main", Array("payload".utf8))]))
        let full = try Data(contentsOf: path)
        try full.prefix(full.count - 2).write(to: path)
        #expect(DevState.takeSnapshotFile(at: path).isEmpty)
        #expect(!fm.fileExists(atPath: path.path))

        try Data(repeating: UInt8(ascii: "x"), count: DevState.desktopMaxFileBytes + 128).write(to: path)
        #expect(DevState.takeSnapshotFile(at: path).isEmpty)
        #expect(!fm.fileExists(atPath: path.path))

        #expect(DevState.writeSnapshotFile(at: path, entries: [("main", Array("fresh".utf8))]))
        #expect(!DevState.writeSnapshotFile(at: path, entries: [("main", [UInt8](repeating: 0x5A, count: DevState.maxRawBytes + 1))]))
        #expect(!fm.fileExists(atPath: path.path), "oversized write must clear stale handoff file")
    }

    @Test func desktopStartupRunsRestoreAfterInitBeforeSetupAndView() {
        #if DEBUG
        struct S { var tab = 0; var input = "" }
        let path = tempStatePath("startup")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        #expect(DevState.writeSnapshotFile(at: path, entries: [("main", Array("4:typed text".utf8))]))
        let hooks = DevStateHooks<S>(
            save: { Array("\($0.tab):\($0.input)".utf8) },
            restore: { s, bytes in
                let text = String(decoding: bytes, as: UTF8.self)
                let parts = text.split(separator: ":", maxSplits: 1)
                s.tab = Int(parts[0]) ?? 0
                s.input = parts.count > 1 ? String(parts[1]) : ""
            }
        )
        var state = S()
        let consumed = DevStateDesktopHandoff.begin(
            hooks: hooks, windowKey: "main", state: &state,
            environment: [DevState.stateFileEnv: path.path]
        )
        #expect(consumed?.path == path.path)
        #expect(state.tab == 4 && state.input == "typed text")
        #expect(!FileManager.default.fileExists(atPath: path.path))
        state.tab = 9
        state.input = "after edit"
        #expect(hooks.save(state) == Array("9:after edit".utf8))

        // No hooks: nothing is consumed.
        var other = S()
        #expect(DevStateDesktopHandoff.begin(hooks: nil as DevStateHooks<S>?, windowKey: "main", state: &other,
                                            environment: [DevState.stateFileEnv: path.path]) == nil)
        #endif
    }

    @Test func devStateBridgeSavesSyncAndRelaunchRestores() {
        let path = tempStatePath("bridge")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
        let bridge = DevStateDesktopBridge.start(path: path, controlAddr: nil, wake: { _ in true })
        #expect(!bridge.savedForRestart)
        #expect(bridge.saveSync([("main", Array("route=/settings;draft=abc".utf8))]))
        #expect(bridge.savedForRestart)
        bridge.shutdown()
        let restored = DevState.takeSnapshotFile(at: path)
        #expect(restored["main"] == Array("route=/settings;draft=abc".utf8))
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    // MARK: - 0ce170aca macOS IME input-source change

    @Test func inputSourceChangeKeepsActiveMarkedTextEnabled() {
        var ime = MacOSImeInputSourceGate(enabled: true)
        // Active marked text: stay enabled so `interpretKeyEvents:` commits the conversion.
        let keptWhileMarked = ime.onInputSourceChanged(hasMarkedText: true)
        #expect(!keptWhileMarked)
        #expect(ime.isEnabled)
        // Marked text gone: disable and report so the host records the new input source.
        let disabled = ime.onInputSourceChanged(hasMarkedText: false)
        #expect(disabled)
        #expect(!ime.isEnabled)
        // Already disabled: nothing to do.
        let again = ime.onInputSourceChanged(hasMarkedText: false)
        #expect(!again)
    }
}
