import Foundation
import Testing
@testable import Rune

@Suite("Android context and custom host directories", .serialized)
struct AndroidDirectoryTests {
    #if os(Windows)
    private let root = "C:/data/user/0/test"
    #else
    private let root = "/data/user/0/test"
    #endif

    private func folder(_ component: String) -> URL {
        URL(fileURLWithPath: "\(root)/\(component)", isDirectory: true)
    }

    @Test func invalidPathsCannotPartiallyReplaceAValidPair() {
        AndroidApp.directories.clear()
        defer { AndroidApp.directories.clear() }
        #expect(AndroidApp.filesDir == nil && AndroidApp.cacheDir == nil)
        for invalid in ["", ".", "./cache", "files", "../other", "\(root)/bad\0path"] {
            #expect(!AndroidApp.setFilesDir(invalid))
            #expect(!AndroidApp.setCacheDir(invalid))
        }
        #expect(AndroidApp.setAppDirs(filesDir: folder("files"), cacheDir: folder("cache")))
        #expect(!AndroidApp.setAppDirs(filesDir: "\(root)/alternate", cacheDir: "bad"))
        #expect(!AndroidApp.setAppDirs(filesDir: "\0", cacheDir: "\(root)/alternate"))
        #expect(!AndroidApp.setCacheDir(URL(string: "https://example.org/data")!))
        #expect(AndroidApp.filesDir == folder("files"))
        #expect(AndroidApp.cacheDir == folder("cache"))
        #expect(AndroidApp.setFilesDir(folder("custom/files")))
        #expect(AndroidApp.setCacheDir(folder("custom/cache")))
        #expect(AndroidApp.filesDir == folder("custom/files"))
        #expect(AndroidApp.cacheDir == folder("custom/cache"))
    }

    @Test func capturesFillOnlyValidMissingSlotsInEitherOrder() {
        AndroidApp.directories.clear()
        defer { AndroidApp.directories.clear() }
        AndroidApp.applyCaptured(files: "", cache: "relative")
        #expect(AndroidApp.filesDir == nil && AndroidApp.cacheDir == nil)
        AndroidApp.applyCaptured(files: "\(root)/files", cache: "\(root)/cache\0")
        #expect(AndroidApp.filesDir == folder("files"))
        #expect(AndroidApp.cacheDir == nil)
        AndroidApp.applyCaptured(files: "\(root)/other", cache: "\(root)/cache")
        #expect(AndroidApp.filesDir == folder("files"))
        #expect(AndroidApp.cacheDir == folder("cache"))
        AndroidApp.directories.clear()
        #expect(AndroidApp.setCacheDir("\(root)/custom"))
        AndroidApp.applyCaptured(files: "\(root)/files", cache: "\(root)/cache")
        #expect(AndroidApp.filesDir == folder("files"))
        #expect(AndroidApp.cacheDir == folder("custom"))
        #expect(AndroidApp.setAppDirs(filesDir: "\(root)/f", cacheDir: "\(root)/c"))
        AndroidApp.applyCaptured(files: "\(root)/files", cache: "\(root)/cache")
        #expect(AndroidApp.filesDir == folder("f"))
        #expect(AndroidApp.cacheDir == folder("c"))
    }

    @Test func filesAloneEnablePreferencesAndAppDirsRequireBoth() throws {
        AndroidApp.directories.clear()
        defer { AndroidApp.directories.clear() }
        func env(_ key: String) -> String? {
            ["HOME": root, "XDG_CONFIG_HOME": "\(root)/xdg"][key]
        }
        #expect(AppDirs.configBase(platform: .android, lookup: env) == nil)
        #expect(AndroidApp.setFilesDir("\(root)/files"))
        #expect(AppDirs.configBase(platform: .android, lookup: env) == folder("files/config"))
        #expect(AppDirs.fromEnv(appId: "notes", platform: .android, lookup: env) == nil)
        #expect(AndroidApp.setCacheDir("\(root)/cache"))
        let paths = try #require(AppDirs.fromEnv(appId: "notes", platform: .android, lookup: env))
        #expect(paths.home == URL(fileURLWithPath: root, isDirectory: true))
        #expect(paths.downloadsDirectory == nil && !paths.isRooted)
        #expect(paths.config == folder("files/config/notes"))
        #expect(paths.data == folder("files/data/notes"))
        #expect(paths.state == folder("files/state/notes"))
        #expect(paths.logs == folder("files/logs/notes"))
        #expect(paths.cache == folder("cache/notes"))
        let sibling = paths.sibling("other/app")
        #expect(sibling.id == "other_app")
        #expect(sibling.logs == folder("files/logs/other_app"))
        #expect(sibling.cache == folder("cache/other_app"))
        #expect(sibling.config == folder("files/config/other_app"))
    }

    @Test func explicitRootWinsEvenWithOnlyTheCacheRegistered() throws {
        AndroidApp.directories.clear()
        defer { AndroidApp.directories.clear() }
        #expect(AndroidApp.setCacheDir("\(root)/cache"))
        #expect(AppDirs.fromEnv(appId: "notes", platform: .android) { _ in nil } == nil)
        let paths = try #require(AppDirs.fromEnv(appId: "notes", platform: .android) { key in
            key == AppDirs.rootEnv ? "\(root)/rooted" : nil
        })
        #expect(paths.isRooted)
        #expect(paths.home == nil)
        #expect(paths.config == folder("rooted/config/notes"))
        #expect(paths.cache == folder("rooted/cache/notes"))
        #expect(paths.logs == folder("rooted/logs/notes"))
    }
}
