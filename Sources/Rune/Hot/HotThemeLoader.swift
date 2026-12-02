import Foundation
import RuneMotion

/// Watches a JSON theme file on disk and pushes live `JsonTheme` reloads into a running `Rune` app.
///
/// Parse failures keep the last valid theme active and report a structured `HotBuildError`
/// so the non-destructive error overlay can surface diagnostics without interrupting editing.
public final class HotThemeLoader: @unchecked Sendable {
    private let url: URL
    private let dark: Bool
    private var watcher: HotFileWatcher?
    private let lock = NSLock()
    private var currentTheme: JsonTheme?
    private var lastError: HotBuildError?

    public init(
        url: URL,
        dark: Bool = true,
        debounceMs: Int = 40,
        onUpdate: @escaping @Sendable (Result<JsonTheme, HotBuildError>) -> Void
    ) throws {
        self.url = url.standardizedFileURL
        self.dark = dark

        let initial = Self.loadTheme(from: self.url, dark: dark)
        switch initial {
        case .success(let t): self.currentTheme = t
        case .failure(let e): self.lastError = e
        }
        onUpdate(initial)

        let targetURL = self.url
        let isDark = dark
        let w = try HotFileWatcher(
            roots: [targetURL],
            extensions: nil,
            debounceMs: debounceMs
        ) { [weak self] _ in
            guard let self else { return }
            let result = Self.loadTheme(from: targetURL, dark: isDark)
            self.lock.lock()
            switch result {
            case .success(let theme):
                self.currentTheme = theme
                self.lastError = nil
            case .failure(let err):
                self.lastError = err
            }
            self.lock.unlock()
            onUpdate(result)
        }
        self.watcher = w
        w.start()
    }

    /// Convenience initializer wiring theme reloads directly to an `AppHandle<State>`.
    public convenience init<State>(
        url: URL,
        dark: Bool = true,
        handle: AppHandle<State>,
        animateColors spring: Spring? = Spring(duration: 0.18, bounce: 0.0),
        debounceMs: Int = 40
    ) throws {
        try self.init(url: url, dark: dark, debounceMs: debounceMs) { result in
            switch result {
            case .success(let theme):
                handle.setTheme(theme, animateColors: spring)
                handle.setHotOverlay(.idle)
            case .failure(let err):
                handle.setHotOverlay(.failed([err]))
            }
        }
    }

    deinit {
        stop()
    }

    public var theme: JsonTheme? {
        lock.lock()
        defer { lock.unlock() }
        return currentTheme
    }

    public var error: HotBuildError? {
        lock.lock()
        defer { lock.unlock() }
        return lastError
    }

    public func stop() {
        watcher?.stop()
    }

    public static func loadTheme(from url: URL, dark: Bool) -> Result<JsonTheme, HotBuildError> {
        do {
            let data = try Data(contentsOf: url)
            let theme = try JsonTheme.parse(data: data, dark: dark)
            return .success(theme)
        } catch {
            return .failure(HotBuildError(
                source: "theme",
                file: url.path,
                line: nil,
                message: "\(error)"
            ))
        }
    }
}
