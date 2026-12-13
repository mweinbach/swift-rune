import Foundation
import Testing
@testable import Rune

@Suite("Platform app directories and atomic preferences")
struct DirectoryResolutionTests {
    private func resolve(_ platform: AppDirs.Convention, _ env: [String: String], id: String = "demo") -> AppDirs? {
        AppDirs.fromEnv(appId: id, platform: platform) { env[$0] }
    }

    @Test func windowsSeparatesRoamingAndLocalFoldersEvenWithoutProfile() throws {
        let env = ["APPDATA": "/users/ada/roaming", "LOCALAPPDATA": "/disk/local"]
        let a = try #require(resolve(.windows, env))
        #expect(a.home == nil && a.downloadsDirectory == nil)
        #expect(a.config.path.hasSuffix("/users/ada/roaming/demo"))
        #expect(a.data == a.config)
        #expect(a.cache.path.hasSuffix("/disk/local/demo/Cache"))
        #expect(a.logs.path.hasSuffix("/disk/local/demo/Logs"))
        #expect(a.state.path.hasSuffix("/disk/local/demo"))
        #expect(a.sibling("other.app") == resolve(.windows, env, id: "other.app"))
        #expect(a.sibling("second").sibling("third") == resolve(.windows, env, id: "third"))
        let derived = try #require(resolve(.windows, ["HOMEDRIVE": "/disk", "HOMEPATH": "/ada"]))
        #expect(derived.home?.path.hasSuffix("/disk/ada") == true)
        #expect(derived.downloadsDirectory?.path.hasSuffix("/disk/ada/Downloads") == true)
        #expect(derived.config.path.hasSuffix("/disk/ada/AppData/Roaming/demo"))
        #expect(derived.cache.path.hasSuffix("/disk/ada/AppData/Local/demo/Cache"))
        #expect(resolve(.windows, ["APPDATA": "/roam"]) == nil)
        #expect(AppDirs.configBase(platform: .windows) { $0 == "APPDATA" ? "/roam" : nil }?.path.hasSuffix("/roam") == true)
    }

    @Test func xdgOverridesWorkWithoutHomeAndRelativeValuesNeverEscape() throws {
        var env = ["XDG_DATA_HOME": "/data", "XDG_CONFIG_HOME": "/config", "XDG_CACHE_HOME": "/cache",
                   "XDG_STATE_HOME": "/state", "XDG_DOWNLOAD_DIR": "relative/path"]
        let d = try #require(resolve(.xdg, env))
        #expect(d.home == nil && d.downloadsDirectory == nil)
        #expect(d.config.path.hasSuffix("/config/demo"))
        #expect(d.cache.path.hasSuffix("/cache/demo"))
        #expect(d.logs.path.hasSuffix("/state/demo/logs"))
        #expect(d.sibling("../sibling") == resolve(.xdg, env, id: "../sibling"))
        env["XDG_CONFIG_HOME"] = "../config"
        #expect(resolve(.xdg, env) == nil)
        env["HOME"] = "/home/ada"
        let home = try #require(resolve(.xdg, env))
        #expect(home.config.path.hasSuffix("/home/ada/.config/demo"))
        #expect(home.downloadsDirectory?.path.hasSuffix("/home/ada/Downloads") == true)
        #expect(AppDirs.configBase(platform: .xdg) { $0 == "XDG_CONFIG_HOME" ? "/single" : nil }?.path.hasSuffix("/single") == true)
    }

    @Test func rootedOverridesAllConventionsAndIDsRemainSingleComponents() throws {
        let env = [AppDirs.rootEnv: "/rooted", "HOME": "/home/ada", "USERPROFILE": "/profile"]
        for platform in [AppDirs.Convention.xdg, .windows, .apple, .browser] {
            let d = try #require(resolve(platform, env, id: "  ../demo:? .  "))
            #expect(d.isRooted)
            #expect(d.config.path.hasSuffix("/rooted/config/.._demo__"))
            #expect(d.sibling("other").logs.path.hasSuffix("/rooted/logs/other"))
            #expect(d.sibling("other").cache.path.hasSuffix("/rooted/cache/other"))
            #expect(d.downloadsDirectory?.path.hasSuffix("/rooted/downloads") == true)
        }
        #expect(resolve(.browser, ["HOME": "/unused"]) == nil)
        #expect(AppDirs.sanitize("..") == "app")
        #expect(AppDirs.sanitize("...") == "app")
        #expect(AppDirs.sanitize("com.example.") == "com.example")
        #expect(AppDirs.sanitize("é|🪴\u{001b}") == "é_🪴_")
        #expect(Prefs.storeKey(forAppId: "../evil/id") == "rune.prefs..._evil_id")
        let apple = try #require(resolve(.apple, ["HOME": "/ada"]))
        #expect(apple.config == apple.data && apple.data == apple.state)
        #expect(apple.config.path.hasSuffix("/ada/Library/Application Support/demo"))
        #expect(apple.logs.path.hasSuffix("/ada/Library/Logs/demo"))
    }

    private struct ReadOnlyStore: StringStore {
        func get(_ key: String) -> Result<String?, StringStoreError> { .failure("denied") }
        func set(_ key: String, value: String) -> Result<Void, StringStoreError> { .failure("denied") }
        func remove(_ key: String) -> Result<Void, StringStoreError> { .failure("denied") }
    }

    @Test func refusalKeepsCurrentSessionValues() {
        let prefs = Prefs.inStore(ReadOnlyStore(), appId: "demo")
        #expect(throws: PrefsError.self) { try prefs.set("volume", value: 75) }
        #expect(prefs.get("volume", as: Int.self) == 75)
        #expect(throws: PrefsError.self) { try prefs.remove("volume") }
        #expect(prefs.keys.isEmpty)
    }

    #if !os(WASI)
    @Test func concurrentWritersPublishCompleteSnapshotsAndPreserveBadBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("prefs.json")
        let corrupt = Data("{invalid".utf8)
        try corrupt.write(to: file)
        let prefs = Prefs.at(file)
        #expect(prefs.keys.isEmpty)
        #expect(try Data(contentsOf: file.appendingPathExtension("bad")) == corrupt)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<48 {
                group.addTask { try prefs.set("k\(index)", value: [index, 42]) }
            }
            try await group.waitForAll()
        }
        let loaded = Prefs.at(file)
        #expect(loaded.keys == prefs.keys)
        for i in 0..<48 {
            #expect(loaded.get("k\(i)", as: [Int].self) == [i, 42])
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!names.contains(where: { $0.hasSuffix(".tmp") }))
        // An unreadable path is not corrupt JSON and must not be moved.
        let notFile = root.appendingPathComponent("parent", isDirectory: true)
        try FileManager.default.createDirectory(at: notFile, withIntermediateDirectories: true)
        #expect(Prefs.at(notFile).keys.isEmpty)
        #expect(FileManager.default.fileExists(atPath: notFile.path))
    }
    #endif
}
