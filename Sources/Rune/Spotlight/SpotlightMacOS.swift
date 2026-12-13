import Foundation
#if os(macOS) && canImport(CoreSpotlight)
import CoreSpotlight
#endif
#if os(macOS) && canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
#if os(macOS) && canImport(AppKit)
import AppKit
import ObjectiveC
#endif

// MARK: - macOS CoreSpotlight backend (`crates/rune/src/spotlight/macos.rs`)
//
// Upstream `dlopen`s CoreSpotlight lazily via objc2; Swift imports the framework (autolinked, no
// extra linker flags) and talks to `CSSearchableIndex` directly. Opening a result arrives through
// AppKit's `application:continueUserActivity:restorationHandler:`, which — like upstream — is added
// once to the host's application delegate class when it does not already implement it.

#if os(macOS) && canImport(CoreSpotlight)
internal enum SpotlightMacOS {
    /// `CSSearchableItemActionType` as exported by CoreSpotlight.
    static var actionType: String { CSSearchableItemActionType }

    /// `CSSearchableItemActivityIdentifier` as exported by CoreSpotlight.
    static var activityIdKey: String { CSSearchableItemActivityIdentifier }

    static func isAvailable() -> Bool {
        CSSearchableIndex.isIndexingAvailable()
    }

    private static func defaultIndex() -> Result<CSSearchableIndex, SpotlightError> {
        guard CSSearchableIndex.isIndexingAvailable() else { return .failure(.unsupported) }
        return .success(CSSearchableIndex.default())
    }

    private static let queue = SpotlightSerialQueue { step, done in
        try autoreleasepool {
            let index = try defaultIndex().get()
            let complete: @Sendable ((any Error)?) -> Void = { error in
                if let error { done(.failure(.failed(error.localizedDescription))) }
                else { done(.success(())) }
            }
            switch step {
            case .index(let items):
                index.indexSearchableItems(items.map(buildSearchableItem), completionHandler: complete)
            case .deleteIDs(let ids):
                index.deleteSearchableItems(withIdentifiers: ids, completionHandler: complete)
            case .deleteDomain(let domain):
                index.deleteSearchableItems(withDomainIdentifiers: [domain], completionHandler: complete)
            case .deleteAll:
                index.deleteAllSearchableItems(completionHandler: complete)
            }
        }
    }

    private static func fileURL(_ urlOrPath: String) -> URL? {
        if urlOrPath.hasPrefix("file://") {
            guard let url = URL(string: urlOrPath), url.isFileURL else { return nil }
            return url
        }
        return URL(fileURLWithPath: urlOrPath)
    }

    /// Builds the `CSSearchableItemAttributeSet` for `item` (`macos::build_attribute_set`).
    static func buildAttributeSet(_ item: SpotlightItem) -> CSSearchableItemAttributeSet {
        let attrs: CSSearchableItemAttributeSet
        if let type = UTType(item.contentTypeId) {
            attrs = CSSearchableItemAttributeSet(contentType: type)
        } else {
            attrs = CSSearchableItemAttributeSet(itemContentType: item.contentTypeId)
        }
        attrs.title = item.title
        if let desc = item.descriptionText {
            attrs.contentDescription = desc
        }
        if !item.keywordList.isEmpty {
            attrs.keywords = item.keywordList
        }
        if let png = item.thumbnailPNGBytes {
            attrs.thumbnailData = Data(png)
        }
        if let urlString = item.thumbnailURLString, let url = fileURL(urlString) {
            attrs.thumbnailURL = url
        }
        return attrs
    }

    /// Builds the `CSSearchableItem` for `item` (`macos::build_searchable_item`).
    static func buildSearchableItem(_ item: SpotlightItem) -> CSSearchableItem {
        let csItem = CSSearchableItem(
            uniqueIdentifier: item.id,
            domainIdentifier: item.domainId,
            attributeSet: buildAttributeSet(item)
        )
        if let secs = item.expirationUnixSecs {
            csItem.expirationDate = Date(timeIntervalSince1970: TimeInterval(secs))
        }
        return csItem
    }

    private static func enqueue(_ step: SpotlightSerialQueue.Step?, operation: String) -> Result<Void, SpotlightError> {
        guard isAvailable() else { return .failure(.unsupported) }
        if let step { queue.enqueue(step, done: SpotlightSerialQueue.log(operation)) }
        return .success(())
    }

    static func index(_ items: [SpotlightItem]) -> Result<Void, SpotlightError> {
        enqueue(items.isEmpty ? nil : .index(items), operation: "index")
    }

    static func delete(_ ids: [String]) -> Result<Void, SpotlightError> {
        enqueue(ids.isEmpty ? nil : .deleteIDs(ids), operation: "delete")
    }

    static func deleteDomain(_ domain: String) -> Result<Void, SpotlightError> {
        enqueue(.deleteDomain(domain), operation: "deleteDomain")
    }

    static func deleteAll() -> Result<Void, SpotlightError> {
        enqueue(.deleteAll, operation: "deleteAll")
    }

    static func replaceDomain(_ domain: String, items: [SpotlightItem],
                              onDone: @escaping SpotlightSerialQueue.Completion) -> Result<Void, SpotlightError> {
        guard isAvailable() else { return .failure(.unsupported) }
        queue.replace(domain: domain, items: items, done: onDone)
        return .success(())
    }

    /// Whether `activityType` is CoreSpotlight's item action (`macos::is_spotlight_activity_type`).
    static func isSpotlightActivityType(_ activityType: String) -> Bool {
        activityType == spotlightActionType || activityType == actionType
    }
}
#endif

#if os(macOS) && canImport(AppKit)
/// Routes `NSUserActivity` continuations from Spotlight into `SpotlightOpenInbox`.
public enum SpotlightActivity {
    /// Extracts the CoreSpotlight item identifier from `activity`, or `nil` for non-Spotlight
    /// activities, missing `userInfo`, non-string values, or blank identifiers.
    public static func itemIdentifier(_ activity: NSUserActivity) -> String? {
        #if canImport(CoreSpotlight)
        return Spotlight.itemIdentifier(
            activityType: activity.activityType,
            userInfo: activity.userInfo,
            actionType: SpotlightMacOS.actionType,
            activityIdKey: SpotlightMacOS.activityIdKey
        )
        #else
        return Spotlight.itemIdentifier(activityType: activity.activityType, userInfo: activity.userInfo)
        #endif
    }

    /// Hands a Spotlight `NSUserActivity` to the shared inbox. Apps with their own
    /// `NSApplicationDelegate` call this from `application(_:continue:restorationHandler:)`.
    /// Returns whether a listening window took (or buffered) the open.
    @discardableResult
    public static func receive(_ activity: NSUserActivity) -> Bool {
        guard let id = itemIdentifier(activity) else { return false }
        return SpotlightOpenInbox.shared.tryReceive(id)
    }

    /// Objective-C type encoding for
    /// `- (BOOL)application:(NSApplication *)app continueUserActivity:(NSUserActivity *)activity restorationHandler:(void (^)(NSArray *))handler`.
    /// `BOOL` is `bool` (`B`) on Apple Silicon and `signed char` (`c`) on Intel.
    public static var continueUserActivityTypeEncoding: String {
        #if arch(arm64)
        return "B@:@@@?"
        #else
        return "c@:@@@?"
        #endif
    }
}

/// Native glue adding `application:continueUserActivity:restorationHandler:` to the current
/// application delegate's class (`macos::install_delegate` / `delegate_handled_elsewhere`).
internal final class SpotlightMacOSGlue: SpotlightOpenGlue, @unchecked Sendable {
    static let shared = SpotlightMacOSGlue()

    private let lock = NSLock()
    private var active = false
    private var hooked: AnyClass?

    private static let selector = NSSelectorFromString("application:continueUserActivity:restorationHandler:")

    var isActive: Bool { lock.withLock { active } }

    func handledElsewhere() -> Bool {
        onMain {
            guard let delegate = NSApplication.shared.delegate as? NSObject else { return false }
            let cls: AnyClass = type(of: delegate)
            if let hooked = self.lock.withLock({ self.hooked }), hooked == cls { return false }
            return delegate.responds(to: Self.selector)
        }
    }

    func install() -> Bool {
        let ok: Bool = onMain {
            guard let delegate = NSApplication.shared.delegate as? NSObject else { return false }
            let cls: AnyClass = type(of: delegate)
            if let hooked = self.lock.withLock({ self.hooked }), hooked == cls { return true }
            if delegate.responds(to: Self.selector) { return false }
            let block: @convention(block) (AnyObject, AnyObject?, NSUserActivity?, AnyObject?) -> ObjCBool = { _, _, activity, _ in
                guard SpotlightMacOSGlue.shared.isActive, let activity else { return false }
                return ObjCBool(SpotlightActivity.receive(activity))
            }
            let imp = imp_implementationWithBlock(block)
            let added = SpotlightActivity.continueUserActivityTypeEncoding.withCString { types in
                class_addMethod(cls, Self.selector, imp, types)
            }
            guard added else {
                FileHandle.standardError.write(Data("rune: could not add continueUserActivity handler to the app delegate\n".utf8))
                return false
            }
            self.lock.withLock { self.hooked = cls }
            // AppKit caches which optional methods its delegate answers when it is set.
            let app = NSApplication.shared
            app.delegate = app.delegate
            return true
        }
        if ok { lock.withLock { active = true } }
        return ok
    }

    func remove() {
        lock.withLock { active = false }
    }

    /// AppKit delegate queries and ObjC class mutation are main-thread only (upstream bails
    /// without a `MainThreadMarker`).
    private func onMain(_ body: @MainActor () -> Bool) -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { body() }
    }
}
#endif
