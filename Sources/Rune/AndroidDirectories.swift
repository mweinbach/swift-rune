import Foundation
#if os(Android)
import CRuneAndroid
#endif

/// NativeActivity, RuneSurfaceView, and custom Android hosts share the
/// process's app-private directories. These accessors never create folders.
public enum AndroidApp {
    /// The app's internal files directory, as returned by Context.getFilesDir().
    public static var filesDir: URL? { directories.snapshot.files }

    /// The app's disposable cache directory, as returned by Context.getCacheDir().
    public static var cacheDir: URL? { directories.snapshot.cache }

    /// Registers a custom host's files directory. A relative path, an empty
    /// string, or an embedded NUL leaves the current directory unchanged.
    @discardableResult
    public static func setFilesDir(_ path: String) -> Bool {
        guard let files = directory(path) else { return false }
        directories.store(files: files, cache: nil)
        return true
    }

    @discardableResult
    public static func setCacheDir(_ path: String) -> Bool {
        guard let cache = directory(path) else { return false }
        directories.store(files: nil, cache: cache)
        return true
    }

    /// Sets both directories atomically. Neither is replaced if either path
    /// is invalid. A later automatic capture preserves explicit overrides.
    @discardableResult
    public static func setAppDirs(filesDir: String, cacheDir: String) -> Bool {
        guard let files = directory(filesDir), let cache = directory(cacheDir) else { return false }
        directories.store(files: files, cache: cache)
        return true
    }

    @discardableResult
    public static func setFilesDir(_ url: URL) -> Bool {
        url.isFileURL && url.baseURL == nil && setFilesDir(url.path)
    }

    @discardableResult
    public static func setCacheDir(_ url: URL) -> Bool {
        url.isFileURL && url.baseURL == nil && setCacheDir(url.path)
    }

    @discardableResult
    public static func setAppDirs(filesDir: URL, cacheDir: URL) -> Bool {
        filesDir.isFileURL && filesDir.baseURL == nil && cacheDir.isFileURL && cacheDir.baseURL == nil &&
            setAppDirs(filesDir: filesDir.path, cacheDir: cacheDir.path)
    }

    private static func directory(_ path: String) -> URL? {
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        #if os(Windows)
        let bytes = Array(path.utf8.prefix(3))
        let drive = bytes.count == 3 && ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0]))
            && bytes[1] == 58 && (bytes[2] == 92 || bytes[2] == 47)
        guard drive || path.hasPrefix("\\\\") || path.hasPrefix("//") else { return nil }
        #else
        guard path.hasPrefix("/") else { return nil }
        #endif
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    final class DirectoryStore: @unchecked Sendable {
        private let lock = NSLock()
        private var files: URL?
        private var cache: URL?
        var snapshot: (files: URL?, cache: URL?) { lock.withLock { (files, cache) } }

        func store(files: URL?, cache: URL?, onlyIfMissing: Bool = false) {
            lock.withLock {
                if let files, !onlyIfMissing || self.files == nil { self.files = files }
                if let cache, !onlyIfMissing || self.cache == nil { self.cache = cache }
            }
        }

        func clear() {
            lock.withLock { files = nil; cache = nil }
        }
    }

    static let directories = DirectoryStore()

    static func applyCaptured(files: String?, cache: String?) {
        directories.store(files: files.flatMap(directory), cache: cache.flatMap(directory), onlyIfMissing: true)
    }

    #if os(Android)
    static func captureDirectories(from context: UnsafeMutableRawPointer?) {
        let old = directories.snapshot
        guard old.files == nil || old.cache == nil else { return }
        var files: UnsafeMutablePointer<CChar>?
        var cache: UnsafeMutablePointer<CChar>?
        rune_android_app_directories(context, &files, &cache)
        defer {
            rune_android_free_string(files)
            rune_android_free_string(cache)
        }
        applyCaptured(files: files.flatMap { String(validatingCString: $0) },
                      cache: cache.flatMap { String(validatingCString: $0) })
    }
    #endif
}
