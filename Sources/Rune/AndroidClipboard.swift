import Foundation
#if os(Android)
import CRuneAndroid
#endif

// MARK: - Android Clipboard & URL Opener (clipboard/android.rs + platform/android/bridge.rs open_url)

/// Error returned when an Android clipboard write cannot be satisfied.
public struct AndroidClipboardError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Write request submitted to the Android clipboard (`clipboard::ClipboardWrite`).
public struct AndroidClipboardWrite: Equatable, Sendable {
    public var content: ClipboardContent
    public var isSecret: Bool

    public init(content: ClipboardContent, isSecret: Bool = false) {
        self.content = content
        self.isSecret = isSecret
    }

    public static func plain(_ text: String, secret: Bool = false) -> AndroidClipboardWrite {
        AndroidClipboardWrite(content: ClipboardContent(text), isSecret: secret)
    }
}

/// Single primary representation written to Android's `ClipboardManager` (`clipboard::android::AndroidForm`).
public enum AndroidClipboardForm: Equatable, Sendable {
    /// Plain text marked with `ClipDescription.EXTRA_IS_SENSITIVE`.
    case secret(String)
    /// Encoded PNG served through the app's unexported `RuneClipboardProvider`.
    case image(Data)
    /// HTML paired with its plain-text fallback (`ClipData.newHtmlText`).
    case html(text: String, html: String)
    /// Plain text (`ClipData.newPlainText`).
    case text(String)
}

/// Pure Android clipboard form selection, read-back assembly, and `RuneClipboardProvider` URI
/// helpers (`crates/rune/src/clipboard/android.rs`).
public enum AndroidClipboard {
    /// Maximum accepted HTML payload size (4 MiB), matching `clipboard::html::MAX_RICH_BYTES`
    /// and `RuneClipboard.MAX_RICH_BYTES`.
    public static let maxRichBytes: Int = 4 * 1024 * 1024

    /// Authority suffix appended to the app's package name for `RuneClipboardProvider`.
    public static let providerAuthoritySuffix: String = ".rune.clipboard"

    /// Path prefix inside `RuneClipboardProvider` serving the active PNG image.
    public static let providerImagePathPrefix: String = "/image/"

    /// Error returned when attempting to copy local file paths with no fallback plain text.
    public static let filesUnsupportedError = "Android clipboard does not support local file paths"

    /// Chooses the Android `ClipData` form for `copy` (`clipboard::android::prepare_form`).
    ///
    /// Secrets always write plain text only so no HTML or image lingers beside a password.
    /// Non-secret writes prefer an image, then HTML beside text, then plain text; a files-only
    /// write fails instead of overwriting the clipboard with an empty string.
    public static func prepareForm(
        _ copy: AndroidClipboardWrite
    ) -> Result<AndroidClipboardForm, AndroidClipboardError> {
        let content = copy.content
        if copy.isSecret {
            return .success(.secret(content.text))
        }
        if let image = content.image {
            return .success(.image(image.pngData))
        }
        if let html = content.html {
            return .success(.html(text: content.text, html: html))
        }
        if !content.files.isEmpty && content.text.isEmpty {
            return .failure(AndroidClipboardError(filesUnsupportedError))
        }
        return .success(.text(content.text))
    }

    /// Assembles a `ClipboardContent` from the raw forms read out of Android's `ClipboardManager`,
    /// capping HTML to `maxRichBytes` and validating any PNG payload through
    /// `ClipboardImage.fromPNG` (`clipboard::android::assemble_content`).
    public static func assembleContent(
        text: String?,
        html: String?,
        png: Data?
    ) -> ClipboardContent? {
        let filteredHtml = html.flatMap { h -> String? in
            (!h.isEmpty && h.utf8.count <= maxRichBytes) ? h : nil
        }
        let image = png.flatMap { ClipboardImage.fromPNG($0) }
        if text == nil && filteredHtml == nil && image == nil {
            return nil
        }
        return ClipboardContent(
            text ?? "",
            html: filteredHtml,
            rtf: nil,
            image: image,
            files: []
        )
    }

    /// Builds the `content://<packageName>.rune.clipboard/image/<token>.png` URI published by
    /// `RuneClipboardProvider`.
    public static func providerImageUri(packageName: String, token: String) -> String {
        "content://\(packageName)\(providerAuthoritySuffix)\(providerImagePathPrefix)\(token).png"
    }

    /// Validates whether a `RuneClipboardProvider` image URI matches the expected package authority
    /// and returns its active token if valid.
    public static func parseProviderImageToken(uri: String, packageName: String) -> String? {
        let prefix = "content://\(packageName)\(providerAuthoritySuffix)\(providerImagePathPrefix)"
        guard uri.hasPrefix(prefix), uri.hasSuffix(".png") else { return nil }
        let start = uri.index(uri.startIndex, offsetBy: prefix.count)
        let end = uri.index(uri.endIndex, offsetBy: -4)
        guard start < end else { return nil }
        let token = String(uri[start..<end])
        guard !token.isEmpty, !token.contains("/"), !token.contains("..") else { return nil }
        return token
    }
}

/// Abstract Android clipboard backend protocol (in-memory for tests, JNI `RuneClipboard` on Android).
public protocol AndroidClipboardBackend: AnyObject, Sendable {
    func write(_ copy: AndroidClipboardWrite) -> Result<Void, AndroidClipboardError>
    func readText() -> String?
    func readContent(all: Bool) -> ClipboardContent?
    func revision() -> UInt64?
    func clear() -> Result<Void, AndroidClipboardError>
}

/// Deterministic in-memory Android clipboard backend verifying form selection, revision tracking,
/// sensitivity flags, and `assembleContent` read-back off-device.
public final class InMemoryAndroidClipboardBackend: AndroidClipboardBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var rev: UInt64 = 0
    private var storedText: String? = nil
    private var storedHtml: String? = nil
    private var storedPng: Data? = nil
    private var storedSensitive: Bool = false

    public init() {}

    public var isLastWriteSensitive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedSensitive
    }

    public func write(_ copy: AndroidClipboardWrite) -> Result<Void, AndroidClipboardError> {
        switch AndroidClipboard.prepareForm(copy) {
        case .failure(let err):
            return .failure(err)
        case .success(let form):
            lock.lock()
            switch form {
            case .secret(let text):
                storedText = text
                storedHtml = nil
                storedPng = nil
                storedSensitive = true
            case .image(let png):
                storedText = nil
                storedHtml = nil
                storedPng = png
                storedSensitive = false
            case .html(let text, let html):
                storedText = text
                storedHtml = html
                storedPng = nil
                storedSensitive = false
            case .text(let text):
                storedText = text
                storedHtml = nil
                storedPng = nil
                storedSensitive = false
            }
            rev &+= 1
            lock.unlock()
            return .success(())
        }
    }

    public func readText() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storedText
    }

    public func readContent(all: Bool) -> ClipboardContent? {
        lock.lock()
        let text = storedText
        let html = storedHtml
        let png = all ? storedPng : nil
        lock.unlock()
        return AndroidClipboard.assembleContent(text: text, html: html, png: png)
    }

    public func revision() -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return rev
    }

    public func clear() -> Result<Void, AndroidClipboardError> {
        lock.lock()
        storedText = nil
        storedHtml = nil
        storedPng = nil
        storedSensitive = false
        rev &+= 1
        lock.unlock()
        return .success(())
    }
}

/// Android external URL opener validating schemes (`http:`, `https:`, `mailto:`) before
/// invoking `RuneView.openUrl(String)` over JNI (`platform/android/bridge.rs::open_url`).
public enum AndroidUrlOpener {
    /// Validates `url` through `UrlOpener.validate` and forwards it to `openImpl` when allowed.
    @discardableResult
    public static func open(
        _ url: String,
        via openImpl: ((String) -> Bool)? = nil
    ) -> Result<String, OpenUrlError> {
        let normalized: String
        do {
            normalized = try UrlOpener.validate(url)
        } catch let err as OpenUrlError {
            return .failure(err)
        } catch {
            return .failure(.failed(String(describing: error)))
        }
        if let openImpl {
            return openImpl(normalized) ? .success(normalized) : .failure(.failed("no app opened it"))
        }
        #if os(Android)
        let ok = normalized.withCString { ptr in
            rune_android_open_url(ptr) != 0
        }
        return ok ? .success(normalized) : .failure(.failed("no app opened it"))
        #else
        return .success(normalized)
        #endif
    }
}
