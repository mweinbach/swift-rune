import Foundation
import Testing
@testable import Rune
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Upstream 239089f70: byte-safe single-instance framing, `App.onOpenArgs`, and the D-Bus opt-out
/// (`open_url/instance/frame_tests.rs`, `handoff_tests.rs`, `tests.rs`, `incoming_tests.rs`,
/// `windows_tests.rs` decode cases).
@Suite("Sync3355 Desktop: single-instance OS args + cwd", .serialized)
struct Sync3355DesktopInstanceTests {
    private typealias F = InstanceFrame

    private static func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    // MARK: frame_tests.rs

    @Test func magicLengthsMatchHeaderLayout() {
        #expect(F.magicV2.count == F.magicLen)
        #expect(F.magicV3.count == F.magicLen)
        #expect(F.headLen == F.magicLen + 4)
        #expect(SingleInstance.magicPrefix == F.magicV2)
        #expect(SingleInstance.magicPrefixV3 == F.magicV3)
    }

    @Test func v3RawFramingRoundTripsNonUTF8BytesAndCwd() throws {
        let rawCwd: [UInt8] = Self.bytes("/home/user/caf") + [0xE9, 0x2D, 0xFF]
        let argFlag = Self.bytes("--new-window")
        let argBadUTF8: [UInt8] = Self.bytes("./notes-") + [0xFE, 0xFF, 0x80] + Self.bytes(".txt")
        let argEmpty: [UInt8] = []
        let argLiteralPrefix = Self.bytes("--rune-launch-id=user-value")

        let wire = F.encodeV3Raw(id: "launch-42", token: "xdg-token-1", cwd: rawCwd,
                                 args: [argFlag, argBadUTF8, argEmpty, argLiteralPrefix])
        #expect(Array(wire.prefix(F.magicLen)) == F.magicV3)
        let bodyLen = Int(F.readLE(wire, at: F.magicLen))
        #expect(bodyLen == wire.count - F.headLen)

        let decoded = try #require(F.decodeV3Raw(Array(wire[F.headLen...])))
        #expect(decoded == F.RawFrame(id: "launch-42", token: "xdg-token-1", cwd: rawCwd,
                                      args: [argFlag, argBadUTF8, argEmpty, argLiteralPrefix]))
    }

    @Test func v3RawRejectsTruncatedAndInvalidMetadataAndSkipsUnknownTags() throws {
        // Truncated tag header.
        #expect(F.decodeV3Raw([1, 0, 0]) == nil)
        // Length past end of body.
        #expect(F.decodeV3Raw([4, 10, 0, 0, 0, UInt8(ascii: "a"), UInt8(ascii: "b")]) == nil)
        // Overflowing length.
        #expect(F.decodeV3Raw([4, 0xFF, 0xFF, 0xFF, 0xFF]) == nil)
        // Non-UTF-8 in TAG_ID / TAG_TOKEN is rejected.
        #expect(F.decodeV3Raw([1, 1, 0, 0, 0, 0xFF]) == nil)
        #expect(F.decodeV3Raw([2, 1, 0, 0, 0, 0xFE]) == nil)

        // Unknown tag with valid length is skipped cleanly.
        var body: [UInt8] = [99, 3, 0, 0, 0, 1, 2, 3]
        body += [4, 2, 0, 0, 0, UInt8(ascii: "o"), UInt8(ascii: "k")]
        let decoded = try #require(F.decodeV3Raw(body))
        #expect(decoded.args == [Self.bytes("ok")])
    }

    @Test func v3OsRoundTripsCwdAndArgs() throws {
        let cwd = OSString("/workspace/project")
        let args: [OSString] = ["--new-window", "./notes"]
        let wire = F.encodeV3(id: "id-1", token: "tok-1", cwd: cwd, args: args)
        let decoded = try #require(F.decodeV3(Array(wire[F.headLen...])))
        #expect(decoded == F.DecodedMessage(id: "id-1", token: "tok-1", cwd: cwd, args: args))
    }

    #if !os(Windows)
    @Test func v3UnixPreservesNonUTF8OsStringsAndCwd() throws {
        let rawCwd = OSString(bytes: Self.bytes("/tmp/dir-") + [0xFF, 0x2D, 0xFE])
        let rawArg = OSString(bytes: Self.bytes("file-") + [0x80, 0xFF] + Self.bytes(".bin"))
        let wire = F.encodeV3(id: "unix-id", token: nil, cwd: rawCwd, args: [rawArg])
        let decoded = try #require(F.decodeV3(Array(wire[F.headLen...])))
        #expect(decoded.cwd == rawCwd)
        #expect(decoded.args == [rawArg])
        #expect(rawArg.string == nil, "non-UTF-8 bytes are not a String")
        #expect(rawArg.lossyString.hasPrefix("file-"))
    }
    #endif

    /// `v3_windows_preserves_unpaired_surrogates_and_rejects_odd_byte_length`, through the
    /// Windows wire helpers every host compiles.
    @Test func v3WindowsWirePreservesUnpairedSurrogatesAndRejectsOddByteLength() throws {
        let badArg: [UInt16] = [0xD800, UInt16(UInt8(ascii: "a")), 0xDC00]
        let badCwd: [UInt16] = [UInt16(UInt8(ascii: "C")), UInt16(UInt8(ascii: ":")), UInt16(UInt8(ascii: "\\")), 0xD801]
        let wire = F.encodeV3Raw(id: "win-id", token: nil, cwd: F.windowsWire(badCwd), args: [F.windowsWire(badArg)])
        let raw = try #require(F.decodeV3Raw(Array(wire[F.headLen...])))
        #expect(raw.cwd.flatMap(F.windowsUnits(fromWire:)) == badCwd)
        #expect(raw.args.map(F.windowsUnits(fromWire:)) == [badArg])
        #expect(F.validUTF16(badArg) == nil)

        // Odd-length payload in TAG_ARG is not valid UTF-16LE.
        #expect(F.windowsUnits(fromWire: [1, 2, 3]) == nil)
    }

    @Test func v2LegacyDecodingKeepsIdTokenAndArgsWithNoCwd() throws {
        let body = "\(F.idArg)legacy-1\0\(F.tokenArg)tok-2\0myapp://open\0--flag"
        let decoded = try #require(F.decodeV2(Self.bytes(body)))
        #expect(decoded == F.DecodedMessage(id: "legacy-1", token: "tok-2", cwd: nil, args: ["myapp://open", "--flag"]))
        #expect(F.decodeV2([0xFF]) == nil)
    }

    @Test func launchArgsAccessorsMatchFields() {
        let args: [OSString] = ["--new-window", "./notes"]
        let launch = LaunchArgs(args: args, cwd: OSString("/tmp/work"))
        #expect(launch.args == args)
        #expect(launch.cwdPath == "/tmp/work")
        #expect(launch.arguments == ["--new-window", "./notes"])
        #expect(launch.cwdURL?.path == "/tmp/work")
        #expect(LaunchArgs(arguments: ["--new-window", "./notes"], cwd: "/tmp/work") == launch)
    }

    @Test func framedPacketDecodesV3AndV2HeadersAndRejectsOthers() throws {
        let v3 = F.encodeV3(id: "pkt", token: nil, cwd: nil, args: ["myapp://a"])
        #expect(try #require(F.decode(packet: v3)).args == ["myapp://a"])
        let v2 = SingleInstance.encodeHandoffMessage(arguments: ["myapp://b", "--x"])
        #expect(try #require(F.decode(packet: v2)).args == ["myapp://b", "--x"])
        #expect(F.decode(packet: Array(v3.dropLast())) == nil)
        var garbage = v3
        garbage[14] = UInt8(ascii: "9")
        #expect(F.decode(packet: garbage) == nil)
        // Oversized declared length.
        var oversized = F.magicV3
        oversized += [0xFF, 0xFF, 0xFF, 0x7F]
        #expect(F.decode(packet: oversized) == nil)
    }

    @Test func launchMessageCarriesIdTokenCwdAndRawArgs() throws {
        let raw = OSString("./notes.txt")
        let packet = SingleInstance.encodeLaunchMessage(arguments: ["--new-window", raw], cwd: "/work/a", token: "tok")
        let decoded = try #require(F.decode(packet: packet))
        #expect(decoded.id == SingleInstance.launchID)
        #expect(SingleInstance.launchID.count == 32)
        #expect(decoded.token == "tok")
        #expect(decoded.cwd == "/work/a")
        #expect(decoded.args == ["--new-window", raw])
        // An oversized launch cannot be handed off.
        let huge = OSString(String(repeating: "x", count: SingleInstance.maxMessageBytes))
        #expect(SingleInstance.encodeLaunchMessage(arguments: [huge], cwd: "/", token: nil).isEmpty)
    }

    // MARK: handoff_tests.rs

    #if !os(Windows)
    @Test func aLaunchTokenAndCwdPreserveOsArgsIncludingNonUTF8() {
        let rawFile = OSString(bytes: Self.bytes("/tmp/caf") + [0xE9, 0x2D, 0xFF] + Self.bytes(".txt"))
        let cwd = OSString(bytes: Self.bytes("/home/user/dir-") + [0xFE])
        let got = InstanceHandoff(message: F.DecodedMessage(
            id: "id-1", token: "compositor-token", cwd: cwd,
            args: ["myapp://open?id=1", "--flag", rawFile]))
        #expect(got.token == "compositor-token")
        #expect(got.cwd == cwd)
        #expect(got.args == ["myapp://open?id=1", "--flag", rawFile],
                "non-UTF-8 args and flags stay intact for onOpenArgs and relaunch")
        #expect(got.utf8Arguments.filter { SingleInstance.isLink($0, schemes: nil) } == ["myapp://open?id=1"])
        #expect(got.deliverArgs)
    }

    @Test func unixSocketReadRoundTripsNonUTF8ArgsAndCwd() throws {
        var fds: [Int32] = [-1, -1]
        #if os(Linux)
        let kind = Int32(SOCK_STREAM.rawValue)
        #else
        let kind = SOCK_STREAM
        #endif
        #expect(socketpair(AF_UNIX, kind, 0, &fds) == 0)
        defer { _ = close(fds[1]) }
        let rawCwd = OSString(bytes: Self.bytes("/tmp/cwd-") + [0xFF, 0xFE])
        let rawArg = OSString(bytes: Self.bytes("./file-") + [0x80, 0xFF] + Self.bytes(".bin"))
        let wire = F.encodeV3(id: "sock-id", token: "xdg-tok", cwd: rawCwd, args: ["--new-window", rawArg])
        let wrote = wire.withUnsafeBytes { write(fds[0], $0.baseAddress, $0.count) }
        #expect(wrote == wire.count)
        _ = close(fds[0])

        let got = try #require(UnixInstance.read(fds[1]))
        #expect(got.id == "sock-id")
        #expect(got.token == "xdg-tok")
        #expect(got.cwd == rawCwd)
        #expect(got.args == ["--new-window", rawArg])
    }
    #endif

    @Test func duplicateLaunchIdsAreActedOnOnce() {
        let id = "dedupe-\(UUID().uuidString)"
        let message = F.DecodedMessage(id: id, token: nil, cwd: nil, args: [])
        SingleInstance.onRelaunch { true }
        #expect(SingleInstance.handleForwarded(message: message))
        #expect(!SingleInstance.handleForwarded(message: message), "a launch that asks again is skipped")
    }

    // MARK: tests.rs

    @Test func singleInstanceDbusGatingRespectsOptOutClaimAndRelease() {
        #expect(SingleInstanceDbus.shouldServe(enabled: true, claimedID: "dev.example.Files", released: false))
        #expect(!SingleInstanceDbus.shouldServe(enabled: false, claimedID: "dev.example.Files", released: false))
        #expect(!SingleInstanceDbus.shouldServe(enabled: true, claimedID: nil, released: false))
        #expect(!SingleInstanceDbus.shouldServe(enabled: true, claimedID: "dev.example.Files", released: true))

        let app = App<Int>(title: "Files", size: Vec2(320, 240), state: 0) { _, _ in el() }
        #expect(app.singleInstanceDbusEnabled, "D-Bus serving is on by default")
        #expect(!app.singleInstanceDbus(false).singleInstanceDbusEnabled)
    }

    @Test func sortSkipsNonUTF8OsArgsWithoutCrashing() {
        #if os(Windows)
        let bad = OSString(units: [0xD800, UInt16(UInt8(ascii: "a"))])
        #else
        let bad = OSString(bytes: Self.bytes("/tmp/bad") + [0xFF] + Self.bytes("name"))
        #endif
        let launch = InstanceHandoff(args: ["myapp://open?id=1", "--new-window", bad])
        #expect(launch.utf8Arguments == ["myapp://open?id=1", "--new-window"])
        #expect(launch.utf8Arguments.filter { SingleInstance.isLink($0, schemes: nil) } == ["myapp://open?id=1"])
        #expect(launch.lossyArguments.count == 3)
    }

    // MARK: incoming_tests.rs

    private final class Glue: IncomingURLGlue, @unchecked Sendable {
        func handledElsewhere() -> Bool { false }
        func install() -> Bool { true }
        func remove() {}
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [LaunchArgs] = []
        func push(_ launch: LaunchArgs) { lock.withLock { items.append(launch) } }
        var all: [LaunchArgs] { lock.withLock { items } }
    }

    @Test func onOpenArgsBuffersBeforeListenDeliversCwdAndHandsOffOnDrop() {
        let inbox = IncomingArgsInbox()
        let glue = Glue()
        let first = Seen()
        let second = Seen()

        inbox.prepare(glue: glue)
        let early = LaunchArgs(arguments: ["--new-window", "./notes"], cwd: "/work/a")
        #expect(inbox.receive(early), "buffered before window starts")

        let firstGuard = inbox.listen(glue: glue) { first.push($0) }
        let secondGuard = inbox.listen(glue: glue) { second.push($0) }
        #expect(firstGuard != nil && secondGuard != nil)
        inbox.settle(glue: glue)

        let live = LaunchArgs(arguments: ["--tab", "file.txt"], cwd: "/work/b")
        #expect(inbox.receive(live))

        firstGuard?.cancel()
        let afterDrop = LaunchArgs(arguments: ["other"], cwd: nil)
        #expect(inbox.receive(afterDrop))

        #expect(first.all == [early, live])
        #expect(second.all == [afterDrop])
        _ = secondGuard
    }

    @Test func onOpenArgsHookRunsThroughTheAppUpdateQueue() {
        let inbox = IncomingArgsInbox()
        let glue = Glue()
        let shared = AppShared<[LaunchArgs]>()
        inbox.prepare(glue: glue)
        let listening = inbox.listen(hook: { (seen: inout [LaunchArgs], launch, _) in seen.append(launch) },
                                     shared: shared, glue: glue)
        #expect(listening != nil)
        inbox.settle(glue: glue)
        let launch = LaunchArgs(arguments: ["--tab", "file.txt"], cwd: "/work/b")
        #expect(inbox.receive(launch))

        var state: [LaunchArgs] = []
        var tx = Tx()
        for update in shared.take().orderedUpdates { _ = update(&state, &tx) }
        #expect(state == [launch])
        listening?.cancel()
    }

    @Test func argsInboxReturnsFalseWhenSettledWithoutListener() {
        let inbox = IncomingArgsInbox()
        let glue = Glue()
        inbox.prepare(glue: glue)
        let none: ((inout Int, LaunchArgs, inout Tx) -> Void)? = nil
        #expect(inbox.listen(hook: none, shared: AppShared<Int>(), glue: glue) == nil)
        inbox.settle(glue: glue)
        #expect(!inbox.receive(LaunchArgs(arguments: ["--flag"], cwd: nil)),
                "settled inbox with no onOpenArgs listener reports unhandled")
    }

    @Test func appOnOpenArgsBuilderStoresTheHook() {
        let app = App<[LaunchArgs]>(title: "Files", size: Vec2(720, 480), state: []) { _, _ in el() }
        #expect(app.onOpenArgsHook == nil)
        let hooked = app.onOpenArgs { seen, launch, _ in seen.append(launch) }
        var state: [LaunchArgs] = []
        var tx = Tx()
        let launch = LaunchArgs(arguments: ["--x"], cwd: "/w")
        hooked.onOpenArgsHook?(&state, launch, &tx)
        #expect(state == [launch])
    }

    // MARK: InstanceLaunches restart payload (relaunch.rs spawn_with)

    @Test func quittingRestartKeepsRawArgsCwdAndToken() {
        final class Box: @unchecked Sendable { var started: [InstanceHandoff] = [] }
        let box = Box()
        let launches = InstanceLaunches(now: { 0 }, quitting: { true }, restartHandoff: { box.started.append($0) })
        let handoff = InstanceHandoff(args: ["--x"], cwd: "/caller", token: "tok")
        launches.receive(handoff) { _ in true }
        #expect(box.started == [handoff])
    }
}
