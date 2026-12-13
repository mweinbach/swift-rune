import Foundation
import Testing
@testable import Rune
#if canImport(CRuneTestSockets)
import CRuneTestSockets
#endif
#if os(Windows)
import WinSDK
#endif

@Suite("Local interaction trace delivery")
struct InteractionDeliveryTests {
    @Test func pathIdentitySkipsSyntheticPortalsButDistinguishesEscapedKeys() {
        let route = InteractionNames.normalize(path: "#0/home/#p/#p132/sidebar/row-x6/#4", keep: 4)
        #expect(route == "home/sidebar/row-x*")
        #expect(InteractionNames.normalize(path: "#!#p43/#project", keep: 4) == "_p*/_project")
        #expect(InteractionNames.normalize(path: "a\u{301}/👩‍💻", keep: 2) == "a_/___")
        #expect(InteractionNames.normalize(path: "row-78", keep: -1).isEmpty)
    }

    #if _pointerBitWidth(_64)
    @Test func byteHashMatchesTheRustCollectorAcrossBlockBoundaries() {
        let samples: [(String, UInt64)] = [
            ("", 0xf456_d268_76d7_2d91), ("a", 0xbd8e_8067_b4be_2f50),
            ("abc", 0xe7cf_bde7_6661_213f), ("abcd", 0x129d_90d0_160e_c9ca),
            ("xyz4321", 0xc9ac_1ba1_24ea_6425), ("xyzw4321", 0xca28_3b9c_b540_7448),
            ("abcdef1234567890", 0x1802_8bfa_1ca4_e86b),
            ("abcdef1234567890A", 0xeed3_7778_ff46_5500),
            ("root/page/modal/control-*/ok", 0x833d_a21d_103d_a221),
            ("👩‍💻", 0x9b01_7912_3bde_3db3),
        ]
        for (s, expected) in samples { #expect(InteractionNames.fxHash(s) == expected) }
    }
    #endif

    @Test func onlyNumericLoopbackOrLocalhostCanActivateExport() {
        for destination in [
            "127.evil.example:4318", "localhost.invalid:4318", "http:///localhost:4318",
            "https://127.0.0.1:4318", "http://127.0.0.1@other:4318", "127.1:4318",
            "127.01.1.1:4318", "127.0.0.256:4318", "127.0.0.1:+1", "127.0.0.1:65536",
            "[::ffff:127.0.0.1]:4318", "[::1%other]:4318", "[0:0::0::1]:4318", "[::]:4318",
        ] {
            #expect(InteractionGate.loopback(destination) == nil, "\(destination)")
            #expect(!InteractionGate.wanted(perfEnv: nil, otelEnv: destination, headless: false))
        }
        #expect(InteractionGate.loopback("http://localhost:4318/api")?.host == "127.0.0.1")
        #expect(InteractionGate.loopback(" 127.23.81.249:9000 ")?.host == "127.23.81.249")
        #expect(InteractionGate.loopback("http://[0:0:0:0:0:0:0:1]:4318/")?.host == "::1")
        #expect(InteractionGate.loopback("[::1]:4318")?.port == 4318)
    }

    @Test func monotonicClockUsesOneStableUnixAnchor() {
        let now = RuneExecutionContext.uptimeNanoseconds
        let unix = InteractionExporter.unixNanoseconds(now)
        #expect(abs(Double(unix) / 1_000_000_000 - Date().timeIntervalSince1970) < 2)
        #expect(InteractionExporter.unixNanoseconds(now + 3_456) - unix == 3_456)
        #expect(InteractionExporter.unixNanoseconds(.max) == .max)
    }

    @Test func rebuiltLabelsExcludeMemoizedRangesAndDominatedAncestors() throws {
        let runtime = Runtime(state: (), viewport: Vec2(300, 100), pixelScale: 1) { _, _ in
            col().key("settings").size(300, 100)
                .child(col().key("results").size(300, 75)
                    .children((0..<14).map { _ in el().size(8, 3) }))
                .child(el().key("save").size(80, 25))
        }
        _ = runtime.frame(at: 0)
        let list = try #require(runtime.flatNodes.first { $0.key == "results" })
        #expect(runtime.interactionPage(at: list.path) == list.path)
        let save = try #require(runtime.flatNodes.first { $0.key == "save" })
        let page = try #require(runtime.flatNodes.first { $0.key == "settings" })
        #expect(runtime.interactionPage(at: save.path) == page.path)
        runtime.interactionTracker.reused = [save.index..<(save.index + 1)]
        let rebuilt = runtime.interactionRebuilt()
        #expect(rebuilt.count == 1)
        #expect(rebuilt.first?.0.hasSuffix("results") == true)
        #expect(rebuilt.first?.1 == 15)
        runtime.interactionTracker.reused = [list.index..<save.index]
        #expect(runtime.interactionRebuilt().map(\.1) == [2, 1])
    }

    #if !os(WASI) && canImport(Dispatch)
    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func append(_ body: String) { lock.withLock { values.append(body) } }
        var bodies: [String] { lock.withLock { values } }
    }

    @Test func drainCombinesRelatedSpansInOneBatchWithoutDuplicating() throws {
        let capture = Capture()
        let out = InteractionOutbox(serviceName: "local-test") { capture.append($0) }
        let names = InteractionNames()
        let meter = InteractionRollup()
        meter.add(route: names.fixed("root"), control: names.fixed("save"), action: "on_press",
                  ms: 1.5, slow: false, contended: false)
        meter.add(route: names.fixed("root"), control: names.fixed("header"), action: "on_hover",
                  ms: 29, slow: true, contended: false)
        out.enqueue(.rollup(meter.takeAll(), from: 100, to: 120))
        #expect(out.finishBatch(timeout: .seconds(5)))
        #expect(out.finishBatch(timeout: .seconds(5)))
        #expect(capture.bodies.count == 1)
        let body = try #require(capture.bodies.first)
        let data = try JSONSerialization.jsonObject(with: Data(body.utf8))
        let root = try #require(data as? [String: Any])
        let resource = try #require((root["resourceSpans"] as? [[String: Any]])?.first)
        let scope = try #require((resource["scopeSpans"] as? [[String: Any]])?.first)
        let spans = try #require(scope["spans"] as? [[String: Any]])
        #expect(spans.count == 2)
        #expect(Set(spans.compactMap { $0["traceId"] as? String }).count == 2)
        #expect(body.contains("rune.version") && body.contains("local-test") && body.contains("process.pid"))
    }

    @Test func samplerParksAndIgnoresSamplesFromThePreviousFrame() {
        let collected = DispatchSemaphore(value: 0)
        let worker = InteractionSamplerWorker {
            collected.signal()
            return InteractionRawStack(pcs: [100], waiting: false, cpuUs: 5)
        }
        worker.start()
        defer { worker.stop() }
        worker.begin()
        worker.hurry()
        #expect(collected.wait(timeout: .now() + .seconds(5)) == .success)
        #expect(worker.end()?.raw.first?.pcs == [100])
        #expect(worker.end() == nil)
    }
    #endif

    #if canImport(CRuneTestSockets) && canImport(Dispatch) && (os(Linux) || os(macOS) || os(Windows))
    @Test func explicitProfilingPostsOneFinalRollupToTheLocalCollector() async {
        await #expect(processExitsWith: .success) { try Self.verifyLocalTrace() }
    }

    private static func verifyLocalTrace() throws {
        var port: UInt16 = 0, error: Int32 = 0
        let listener = rune_test_socket_listen(&port, &error)
        guard listener != -1 else { throw NSError(domain: "RuneTestSocket", code: Int(error)) }
        defer { rune_test_socket_close(listener) }
        func set(_ name: String, _ value: String) {
            #if os(Windows)
            let ok = name.withCString(encodedAs: UTF16.self) { key in
                value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(key, $0) }
            }
            precondition(ok)
            #else
            precondition(setenv(name, value, 1) == 0)
            #endif
        }
        set("RUNE_PERF", "1")
        set("RUNE_PERF_SLOW_MS", "60000")
        set("OTEL_EXPORTER_OTLP_ENDPOINT", "http://localhost:\(port)/ignored")
        let capture = Capture()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            let socket = rune_test_socket_accept(listener)
            guard socket != -1 else { return }
            defer { rune_test_socket_close(socket) }
            var bytes: [UInt8] = []
            var chunk = [UInt8](repeating: 0, count: 1_024)
            while bytes.count < 1 << 20 {
                let n = chunk.withUnsafeMutableBytes { rune_test_socket_read(socket, $0.baseAddress, $0.count) }
                guard n > 0 else { return }
                bytes.append(contentsOf: chunk.prefix(Int(n)))
                let text = String(decoding: bytes, as: UTF8.self)
                guard let header = text.range(of: "\r\n\r\n"),
                      let length = text.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("Content-Length: ") }),
                      let size = Int(length.dropFirst("Content-Length: ".count)),
                      text[header.upperBound...].utf8.count >= size else { continue }
                capture.append(text)
                let response = Array("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                _ = response.withUnsafeBytes { rune_test_socket_write(socket, $0.baseAddress, $0.count) }
                return
            }
        }
        let runtime = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().key("accept").size(100, 100).onClick { state, _ in state += 1 }
        }
        _ = runtime.frame(at: 0)
        runtime.pointerDown(at: Vec2(10, 10), at: 0.01)
        runtime.pointerUp(at: Vec2(10, 10), at: 0.02)
        _ = runtime.frame(at: 0.03)
        runtime.interactionFlush()
        precondition(done.wait(timeout: .now() + .seconds(5)) == .success)
        let request = try #require(capture.bodies.first)
        precondition(request.hasPrefix("POST /v1/traces HTTP/1.1\r\n") && request.contains("Content-Type: application/json"))
        precondition(request.contains("ui.rollup") && request.contains("on_press") && request.contains("accept"))
    }
    #endif
}
