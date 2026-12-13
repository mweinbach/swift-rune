#if os(Linux)
import Foundation
import Glibc
import Testing
@testable import RuneSpeech

struct SpeechDispatcherTests {
    @Test func ssipMultilineRepliesAndAsynchronousNotifications() throws {
        var parser = SSIP.Parser()
        for bad in ["", "2", "200", "200é\r\n", "200😀\r\n", "😀200 OK", "200\tOK"] {
            let ignored = parser.feed(bad)
            #expect(ignored == nil)
        }
        _ = parser.feed("249-Alex\ten_US\tnone\r\n")
        _ = parser.feed("249-Sora\tja_JP\tnone\r\n")
        let result = parser.feed("249 OK VOICE LIST SENT\r\n")
        let voices = SSIP.voices(try #require(result?.lines))
        #expect(voices == [.new("Alex", "Alex", "en-US").isDefault(true), .new("Sora", "Sora", "ja-JP")])
        let id = UtteranceID(5)
        let expected: [SpeechEvent] = [.word(id: id, byteRange: 6..<11), .started(id: id),
            .finished(id: id), .cancelled(id: id), .paused(id: id), .resumed(id: id)]
        for (index, event) in expected.enumerated() {
            let code = 700 + index
            _ = parser.feed("\(code)-42\r\n")
            _ = parser.feed("\(code)-1\r\n")
            if index == 0 { _ = parser.feed("700-w6_11") }
            let message = parser.feed("\(code) EVENT")
            #expect(message?.id == 42)
            #expect(message?.event(for: id) == event)
        }
        for bad in ["bad", "w11_6", "w-1_0", "w1", "w1_bad"] { #expect(SSIP.wordMark(bad) == nil) }
    }

    @Test func markupAndParameters() {
        #expect(SSIP.dotStuff(".leading\nnormal\r\n..double") == "..leading\r\nnormal\r\n...double\r\n.\r\n")
        #expect(SSIP.ssml("Hi & <bye>") ==
            "<speak><mark name=\"w0_2\"/>Hi <mark name=\"w3_4\"/>&amp; <mark name=\"w5_6\"/>&lt;<mark name=\"w6_9\"/>bye<mark name=\"w9_10\"/>&gt;</speak>")
        let many = SSIP.ssml(String(repeating: "word ", count: SSIP.maxMarks + 5))
        #expect(many.components(separatedBy: "<mark name=").count == SSIP.maxMarks + 1)
        #expect(many.hasSuffix("word word word word word </speak>"))
        #expect(SSIP.clean("a\r\nb\u{0}\n") == "ab")
        #expect(SSIP.rate(1) == 0 && SSIP.rate(4) == 100 && SSIP.rate(0.1) == -100)
        #expect(SSIP.pitch(1) == 0 && SSIP.pitch(2) == 100 && SSIP.pitch(0.5) == -100)
        #expect(SSIP.volume(0) == -100 && SSIP.volume(1) == 100 && SSIP.volume(0.5) == 0)
    }

    @Test func endpointsPreferExplicitAddressThenRuntimeThenHome() {
        let base = ["XDG_RUNTIME_DIR": "/tmp/u/", "HOME": "/home/u"]
        #expect(SSIP.Endpoint.resolve([:]) == nil)
        #expect(SSIP.Endpoint.resolve(["HOME": "/home/u/"]) == .unix("/home/u/.speech-dispatcher/speechd.sock"))
        #expect(SSIP.Endpoint.resolve(base) == .unix("/tmp/u/speech-dispatcher/speechd.sock"))
        let cases: [(String, SSIP.Endpoint)] = [("inet_socket:host:9000", .tcp("host", 9000)),
            ("inet_socket:host", .tcp("host", 6560)), ("unix_socket:/a", .unix("/a")), ("/b", .unix("/b"))]
        for (address, endpoint) in cases {
            var env = base
            env["SPEECHD_ADDRESS"] = address
            #expect(SSIP.Endpoint.resolve(env) == endpoint)
        }
    }

    private static func bindUnix(_ fd: Int32, path: String) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Glibc.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    private static let mayBindUnixSockets: Bool = {
        let path = "/tmp/rune-speech-check-\(UUID().uuidString).sock"
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(fd) }
        if bindUnix(fd, path: path) != 0 { return errno != EPERM && errno != EACCES }
        unlink(path)
        return true
    }()

    @Test(.enabled(if: Self.mayBindUnixSockets, "Requires permission to bind a temporary AF_UNIX socket"))
    func mockUnixServerReturnsBoundariesAndRestoresTheDefaultVoice() throws {
        let path = "/tmp/rune-speech-\(UUID().uuidString).sock"
        let server = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        try #require(server >= 0)
        defer { close(server) }
        let bound = Self.bindUnix(server, path: path)
        try #require(bound == 0, "Unix bind errno \(errno)")
        defer { unlink(path) }
        try #require(listen(server, 1) == 0)
        let closed = DispatchSemaphore(value: 0)
        let restored = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var ready = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
            guard poll(&ready, 1, 3000) == 1 else { return }
            let client = accept(server, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            var line = [UInt8]()
            var byte: UInt8 = 0
            var count = 0
            while recv(client, &byte, 1, 0) == 1 {
                if byte == 13 { continue }
                if byte != 10 { line.append(byte); continue }
                let command = String(decoding: line, as: UTF8.self)
                line.removeAll()
                let response: String
                switch command {
                case "LIST SYNTHESIS_VOICES":
                    response = "249-MockVoice\ten_US\tnone\r\n249 OK LIST\r\n"
                case "SPEAK": response = "230 OK RECEIVING DATA\r\n"
                case ".":
                    count += 1
                    response = "225-\(count)\r\n225 OK QUEUED\r\n701-\(count)\r\n701-1\r\n701 BEGIN\r\n" +
                        "700-\(count)\r\n700-1\r\n700-w0_5\r\n700 INDEX MARK\r\n" +
                        "700-\(count)\r\n700-1\r\n700-w6_11\r\n700 INDEX MARK\r\n" +
                        "702-\(count)\r\n702-1\r\n702 END\r\n"
                case "SET SELF SYNTHESIS_VOICE MockVoice":
                    restored.signal()
                    response = "200 OK\r\n"
                case "QUIT": response = "231 BYE\r\n"
                default:
                    if command.hasPrefix("<speak>") { continue }
                    response = "200 OK\r\n"
                }
                let length = response.utf8.count
                let sent = response.withCString { send(client, $0, length, Int32(MSG_NOSIGNAL)) }
                guard sent == length else { return }
                if command == "QUIT" { closed.signal(); return }
            }
        }
        do {
            let speech = Speech { LinuxSpeech($0, endpoint: .unix(path)) }
            #expect(speech.isAvailable)
            #expect(speech.voices == [.new("MockVoice", "MockVoice", "en-US").isDefault(true)])
            let ids = [speech.speak("Hello world", options: .init().voice("Alternate")), speech.enqueue("Hello again")]
            let deadline = Date(timeIntervalSinceNow: 3)
            while speech.isActive && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
            let events = ids.flatMap { id -> [SpeechEvent] in
                [.started(id: id), .word(id: id, byteRange: 0..<5), .word(id: id, byteRange: 6..<11), .finished(id: id)]
            }
            #expect(speech.takeEvents() == events)
            #expect(speech.state == .idle)
            #expect(restored.wait(timeout: .now()) == .success)
        }
        #expect(closed.wait(timeout: .now() + .seconds(3)) == .success)
    }
}
#endif
