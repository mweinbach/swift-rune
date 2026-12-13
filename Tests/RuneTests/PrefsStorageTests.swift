// crates/rune-core/src/{prefs_tests,prefs_storage_tests}.rs
import Foundation
import Testing
@testable import Rune

@Suite("Preference snapshots, shared writers and storage availability")
struct PrefsStorageTests {
    private final class Store: StringStore, @unchecked Sendable {
        let memory = MemoryStringStore()
        private let lock = NSLock()
        private var read: StringStoreError?
        private var write: StringStoreError?
        func fail(read: StringStoreError? = nil, write: StringStoreError? = nil) {
            lock.withLock { self.read = read; self.write = write }
        }
        func get(_ key: String) -> Result<String?, StringStoreError> {
            if let error = lock.withLock({ read }) { return .failure(error) }
            return memory.get(key)
        }
        func set(_ key: String, value: String) -> Result<Void, StringStoreError> {
            if let error = lock.withLock({ write }) { return .failure(error) }
            return memory.set(key, value: value)
        }
        func remove(_ key: String) -> Result<Void, StringStoreError> {
            if let error = lock.withLock({ write }) { return .failure(error) }
            return memory.remove(key)
        }
    }

    @Test func domNamesOverrideLegacyCodesAndFallbackMessages() {
        #expect(PrefsError.classifyStorageError(name: "SecurityError", code: 22,
                                               detail: "QuotaExceededError") == .storageBlocked("QuotaExceededError"))
        #expect(PrefsError.classifyStorageError(name: "QuotaExceededError", code: 18,
                                               detail: "SecurityError") == .quotaExceeded("SecurityError"))
        for code: UInt32 in [22, 1014] {
            #expect(PrefsError.classifyStorageError(code: code, detail: "full") == .quotaExceeded("full"))
        }
        #expect(PrefsError.classifyStorageError(code: 18, detail: "denied") == .storageBlocked("denied"))
        for why in ["no localStorage", "no window", "SecurityError", "access is denied",
                    "Storage is disabled", "Operation is insecure", "private browsing"] {
            #expect(StringStoreError(why).prefsError == .storageBlocked(why))
        }
        #expect(StringStoreError("DOMException: NS_ERROR_DOM_QUOTA_REACHED").prefsError.description.contains("quota"))
        #expect(StringStoreError("unexpected").prefsError == .io("unexpected"))
        let tooLarge = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteOutOfSpace.rawValue)
        guard case .quotaExceeded = PrefsError.ioError(tooLarge) else { Issue.record("Disk full"); return }
        #if os(Linux) || canImport(Darwin)
        for code in [EDQUOT, ENOSPC] {
            let disk = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            let nested = NSError(domain: NSCocoaErrorDomain, code: 1, userInfo: [NSUnderlyingErrorKey: disk])
            guard case .quotaExceeded = PrefsError.ioError(nested) else { Issue.record("Disk quota"); return }
        }
        #endif
    }

    @Test func deniedAtStartupRemembersSessionValuesAndRecovers() throws {
        let store = Store()
        store.fail(read: .storageBlocked("denied"))
        let settings = Prefs.inStore(store, appId: "test")
        #expect(!settings.isPersistent)
        #expect(!settings.lastSaveOK)
        #expect(throws: PrefsError.storageBlocked("denied")) { try settings.set("theme", value: "night") }
        #expect(settings.get("theme", as: String.self) == "night")
        #expect(!settings.reload())
        #expect(settings.contains("theme"))
        store.fail()
        try settings.set("theme", value: "day")
        #expect(settings.lastSaveOK)
        #expect(settings.isPersistent)
        store.fail(write: .quotaExceeded("full"))
        #expect(throws: PrefsError.quotaExceeded("full")) { try settings.set("unsaved", value: 9) }
        #expect(settings.isPersistent)
        #expect(!settings.lastSaveOk)
        #expect(settings.get("unsaved", as: Int.self) == 9)
        #expect(throws: PrefsError.quotaExceeded("full")) { try settings.clear() }
        #expect(settings.keys.isEmpty)
        store.fail(read: "SecurityError")
        #expect(!settings.reload())
        #expect(!settings.isPersistent)
        store.fail()
        #expect(settings.reload())
        #expect(settings.isPersistent)
        #expect(!settings.lastSaveOK)
        #expect(settings.get("theme", as: String.self) == "day")
        try settings.remove("absent")
        #expect(settings.lastSaveOK)
        #expect(throws: PrefsError.self) { try settings.set("nan", value: Double.nan) }
        #expect(!settings.lastSaveOK)
        #expect(!settings.contains("nan"))
    }

    @Test func corruptStoreQuarantinePreservesTheOnlyCopyOnFailure() throws {
        let store = Store()
        let key = Prefs.storeKey(forAppId: "quarantine")
        try store.set(key, value: "{ corrupt").get()
        store.fail(write: .quotaExceeded("full"))
        let preferences = Prefs.inStore(store, appId: "quarantine")
        #expect(throws: PrefsError.quotaExceeded("full")) { try preferences.set("k", value: true) }
        #expect(!preferences.reload())
        #expect(preferences.contains("k"))
        #expect(store.memory.snapshot() == [key: "{ corrupt"])
        store.fail()
        try preferences.clear()
        #expect(store.memory.snapshot() == [key: "{}", key + ".bad": "{ corrupt"])
        #expect(preferences.keys.isEmpty)
    }

    private func exerciseWriters(_ open: () -> Prefs, disappear: () throws -> Void) throws {
        let a = open(), b = open()
        try a.set("first", value: "नमस्ते")
        try b.set("second", value: [1, 2])
        #expect(b.get("first", as: String.self) == "नमस्ते")
        #expect(!a.contains("second"))
        try a.remove("missing")
        #expect(a.get("second", as: [Int].self) == [1, 2])
        try a.remove("first")
        try b.set("third", value: true)
        #expect(!b.contains("first"))
        #expect(a.reload())
        #expect(!a.reload())
        try disappear()
        try a.remove("missing")
        try b.remove("third")
        #expect(a.keys.isEmpty)
        #expect(b.keys.isEmpty)
        try a.set("saved", value: 1)
        try b.clear()
        #expect(a.reload())
        #expect(!a.contains("saved"))
    }

    @Test func siblingStoreMutationsUseTheCurrentSnapshot() throws {
        let store = MemoryStringStore()
        try exerciseWriters({ Prefs.inStore(store, appId: "multi") }) {
            try store.remove(Prefs.storeKey(forAppId: "multi")).get()
        }
        let mem = Prefs.memory()
        try mem.set("session", value: true)
        #expect(!mem.reload())
        try mem.clear()
        #expect(mem.keys.isEmpty)
        #expect(!mem.isPersistent)
    }

    #if !os(WASI)
    @Test func absentFilesAndFailedSidecarLocksNeverOverwrite() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let path = dir.appendingPathComponent("prefs.json")
        let prefs = Prefs.at(path)
        try prefs.remove("absent")
        try prefs.clear()
        #expect(!prefs.reload())
        #expect(!fm.fileExists(atPath: dir.path))
        try exerciseWriters({ Prefs.at(path) }) { try fm.removeItem(at: path) }
        try prefs.set("keep", value: 1)
        let saved = try Data(contentsOf: path)
        let sidecar = path.appendingPathExtension("lock")
        try fm.removeItem(at: sidecar)
        try fm.createDirectory(at: sidecar, withIntermediateDirectories: true)
        #expect(throws: PrefsError.self) { try prefs.set("other", value: 3) }
        #expect(prefs.contains("other"))
        #expect(throws: PrefsError.self) { try prefs.clear() }
        #expect(prefs.keys.isEmpty)
        #expect(try Data(contentsOf: path) == saved)
    }

    @Test func quarantineFailureProtectsOriginalUntilRetry() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let path = dir.appendingPathComponent("prefs.json")
        let bad = path.appendingPathExtension("bad")
        try fm.createDirectory(at: bad, withIntermediateDirectories: true)
        let corrupt = Data("[1,2]".utf8)
        try corrupt.write(to: path)
        let prefs = Prefs.at(path)
        #expect(throws: PrefsError.self) { try prefs.set("temporary", value: 7) }
        #expect(!prefs.reload())
        #expect(prefs.contains("temporary"))
        #expect(try Data(contentsOf: path) == corrupt)
        try fm.removeItem(at: bad)
        try prefs.clear()
        #expect(try Data(contentsOf: bad) == corrupt)
        #expect(try Data(contentsOf: path) == Data("{}".utf8))
    }

    @Test func storageEstimatesAndUnavailableNativeCapabilities() async {
        #expect(StorageEstimate.parse(usage: -1, quota: .nan) == nil)
        #expect(StorageEstimate.parse(usage: 1.9, quota: nil) == StorageEstimate(usage: 1))
        #expect(StorageEstimate.parse(usage: .infinity, quota: .greatestFiniteMagnitude)?.quota == UInt64.max)
        #expect(StorageEstimate(usage: 32).remaining() == nil)
        #expect(StorageEstimate(usage: 32, quota: 31).remaining() == 0)
        #expect(StorageEstimate(usage: 32, quota: 42).remaining() == 10)
        #expect(await storagePersist() == nil)
        #expect(await storagePersisted() == nil)
        #expect(await storageEstimate() == nil)
    }
    #endif
}
