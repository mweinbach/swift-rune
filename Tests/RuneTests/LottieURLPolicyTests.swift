import Foundation
import Testing
@testable import Rune

@Suite("Lottie URL validation")
struct LottieURLPolicyTests {
    @Test func invalidTargetsCannotReachAnInjectedFetcher() {
        let cache = LottieCache()
        let blocked = [
            "",
            "http://example.com/a.lottie",
            "javascript:alert(1)",
            "data:application/json;base64,e30=",
            "ftp://example.com/a.lottie",
            "gopher://127.0.0.1:70/",
            "blob:https://example.com/123",
            "https://localhost/a.lottie",
            "https://sub.localhost/a.lottie",
            "https://127.0.0.1/a.lottie",
            "https://127.1/a.lottie",
            "https://2130706433/a.lottie",
            "https://0x7f000001/a.lottie",
            "https://0.0.0.0/a.lottie",
            "https://0.1.2.3/a.lottie",
            "https://10.0.0.1/a.lottie",
            "https://172.16.0.1/a.lottie",
            "https://192.168.1.1/a.lottie",
            "https://169.254.169.254/latest/meta-data/",
            "https://100.64.0.1/a.lottie",
            "https://[::1]/a.lottie",
            "https://[::ffff:127.0.0.1]/a.lottie",
            "https://[::ffff:169.254.169.254]/a.lottie",
            "https://[64:ff9b::127.0.0.1]/a.lottie",
            "https://[64:ff9b::169.254.169.254]/a.lottie",
            "https://[2002:7f00:0001::1]/a.lottie",
            "https://[2002:a9fe:a9fe::1]/a.lottie",
            "https://[2001::1]/a.lottie",
            "https://[2001::4136:e378:8000:63bf:5601:5601]/a.lottie",
            "https://[2001:db8::1]/a.lottie",
            "https://[fe80::1]/a.lottie",
            "https://[fc00::1]/a.lottie",
            "https://metadata.google.internal/a.lottie",
            "https://user:pass@cdn.example.com/a.lottie",
            "//cdn.example.com/a.lottie",
            "../secret.lottie",
            "assets/../../etc/passwd",
            "https://cdn.example.com/a.lottie\r\nX-Inject: 1",
            " https://192.168.0.1/a.lottie",
            " //host/a.lottie",
            "https://cdn.example.com/a.lottie ",
            "https://%31%32%37.0.0.1/a.lottie",
            "https://127.0.0.1%2e/a.lottie",
            "https://\u{ff11}\u{ff12}\u{ff17}.0.0.1/a.lottie",
            "https://127\u{3002}0\u{3002}0\u{3002}1/a.lottie",
            "assets/%2e%2e/%2e%2e/x.json",
            "https://cdn.example.com/assets/%2e%2e/secret.json",
            "https://[64:ff9b:1::127.0.0.1]/a.lottie",
            "https://cdn.example.com\\@127.0.0.1/a.lottie",
            "https:\\\\127.0.0.1\\a.lottie",
            "/\\evil.com/a.lottie",
            "\\/evil.com/a.lottie",
            "\\\\host\\share\\a.lottie",
            "\\\\.\\NUL",
            "\\\\?\\C:\\a.lottie",
            "\\??\\C:\\a.lottie",
            "file:////host/share/a.lottie",
            "file://localhost//host/share/a.lottie",
            "file:///%5c%5chost%5cshare%5ca.lottie",
            "file:////./NUL",
            "https://0177.0.0.1/a.lottie",
            "https://cdn.example.com/a b.lottie",
        ]
        for bad in blocked {
            let rejected = cache.loadUrlWithFetcher(bad, policy: .strict()) { _, _ in
                Issue.record("A rejected URL reached the fetcher")
                return Data()
            }
            guard case .error(.urlRejected) = rejected.status else {
                Issue.record("Accepted unsafe URL \(bad.debugDescription)")
                continue
            }
            #expect(rejected.sourceUrl == bad)
        }
        #expect(cache.stats.misses == 0 && cache.isEmpty)
    }

    @Test func checkedSpellingIsUsedForFetchAndCache() throws {
        let cache = LottieCache()
        let policy = LottieUrlPolicy.httpsOnly().withAllowedHosts(["CDN.EXAMPLE.COM."])
        let remote = cache.loadUrlWithFetcher("HTTPS://CDN.EXAMPLE.COM:443/anim/hero.json", policy: policy) { url, cap in
            #expect(url == "https://cdn.example.com/anim/hero.json")
            #expect(cap == DotLottieLimits().maxArchiveBytes)
            return Data(LottieFixtures.movingBox.utf8)
        }
        #expect(try remote.wait().name == "Moving Box")
        #expect(remote.sourceUrl == "https://cdn.example.com/anim/hero.json")
        let duplicate = cache.urlWithPolicy("https://cdn.example.com./anim/hero.json", policy: policy)
        #expect(duplicate === remote)
        let onlyOtherHost = LottieUrlPolicy.httpsOnly().withAllowedHosts(["other.example"])
        let denied = cache.urlWithPolicy("https://cdn.example.com/anim/hero.json", policy: onlyOtherHost)
        guard case .error(.urlRejected) = denied.status else {
            Issue.record("cache hit bypassed a stricter policy")
            return
        }
        #expect(try policy.validate("https://CDN.EXAMPLE.COM?mode=1") == .remoteUrl("https://cdn.example.com/?mode=1"))
        #expect(throws: LottieError.self) { try policy.validate("https://other.example.com/logo.json") }
        #expect(throws: LottieError.self) { try policy.validate("local.json") }
        #expect(throws: LottieError.self) { try policy.withMaxUrlBytes(4).validate("https://cdn.example.com") }
        let v6 = try LottieUrlPolicy.httpsOnly().validate("https://[2606:4700:4700:0000:0000:0000:0000:1111]/a.json")
        #expect(v6 == .remoteUrl("https://[2606:4700:4700::1111]/a.json"))
        let dev = try LottieUrlPolicy.allowLocalDev().validate("http://127.0.0.1:8080/dev.json")
        #expect(dev == .remoteUrl("http://127.0.0.1:8080/dev.json"))
    }

    #if !os(WASI)
    @Test func filesAreBoundedAndRemoteNetworkIsOptIn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("moving box.json")
        try Data(LottieFixtures.movingBox.utf8).write(to: file)
        let cache = LottieCache()
        for h in [cache.file(file.path), cache.url(file.path), cache.url(file.absoluteString)] {
            #expect(try h.wait().name == "Moving Box")
        }
        #expect(throws: LottieError.self) { try cache.file(dir.path).wait() }
        #expect(throws: LottieError.self) { try cache.file(file.path + "\0").wait() }
        var config = LottieCacheConfig()
        config.limits.maxArchiveBytes = 4
        let limited = LottieCache(config: config)
        #expect(throws: LottieError.self) { try limited.file(file.path).wait() }
        let oversized = limited.loadUrlWithFetcher("https://cdn.example/asset", policy: .strict()) { _, _ in
            Data(repeating: 0, count: 5)
        }
        #expect(throws: LottieError.archiveSizeLimitExceeded(bytes: 5, max: 4)) { try oversized.wait() }
        let remote = cache.url("https://cdn.example/animation.json")
        #expect(throws: LottieError.self) { try remote.wait() }
        if case .error(.urlRejected) = remote.status {} else { Issue.record("unexpected native URL result") }
    }
    #endif
}
