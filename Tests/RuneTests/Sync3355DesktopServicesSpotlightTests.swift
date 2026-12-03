import XCTest
import Foundation
#if os(macOS)
import CoreSpotlight
#endif
@testable import Rune

/// Ports `crates/rune/src/spotlight/tests.rs` (upstream a3b1dc777).
final class Sync3355DesktopServicesSpotlightTests: XCTestCase {
    private let samplePNG: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    ]

    private func isOK(_ result: Result<Void, SpotlightError>) -> Bool {
        if case .success = result { return true }
        return false
    }

    private func error(_ result: Result<Void, SpotlightError>) -> SpotlightError? {
        if case .failure(let err) = result { return err }
        return nil
    }

    private func isInvalid(_ result: Result<Void, SpotlightError>) -> Bool {
        if case .invalid = error(result) { return true }
        return false
    }

    func testSpotlightItemDefaultsAndNormalization() {
        let basic = SpotlightItem(id: "  note:1\0  ", title: "  Quarterly\0 Plan  ")
        XCTAssertEqual(basic.id, "note:1")
        XCTAssertEqual(basic.title, "Quarterly Plan")
        XCTAssertNil(basic.domainId)
        XCTAssertNil(basic.descriptionText)
        XCTAssertTrue(basic.keywordList.isEmpty)
        XCTAssertEqual(basic.contentTypeId, spotlightDefaultContentType)
        XCTAssertEqual(spotlightActionType, "com.apple.corespotlightitem")
        XCTAssertEqual(spotlightActivityIdKey, "kCSSearchableItemActivityIdentifier")
        XCTAssertNil(basic.thumbnailPNGBytes)
        XCTAssertNil(basic.thumbnailURLString)
        XCTAssertNil(basic.expirationUnixSecs)
        XCTAssertTrue(isOK(basic.validate()))

        let rich = SpotlightItem(id: "doc-42", title: "Architecture Notes")
            .domain("  com.example.docs  ")
            .description("  CoreSpotlight design summary  ")
            .keyword("  search ")
            .keywords(["spotlight", "", "   ", "search", "macos\0", "spotlight"])
            .contentType("  public.text  ")
            .thumbnailPNG(samplePNG)
            .thumbnailURL("  file:///tmp/thumb.png  ")
            .expiration(Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(rich.domainId, "com.example.docs")
        XCTAssertEqual(rich.descriptionText, "CoreSpotlight design summary")
        XCTAssertEqual(rich.keywordList, ["search", "spotlight", "macos"])
        XCTAssertEqual(rich.contentTypeId, "public.text")
        XCTAssertEqual(rich.thumbnailPNGBytes, samplePNG)
        XCTAssertEqual(rich.thumbnailURLString, "file:///tmp/thumb.png")
        XCTAssertEqual(rich.expirationUnixSecs, 1_800_000_000)
        XCTAssertTrue(isOK(rich.validate()))

        // Clearing optional fields and resetting content type to default on empty input.
        let cleared = rich
            .domain("   ")
            .description("")
            .contentType("  ")
            .thumbnailPNG([UInt8]())
            .thumbnailURL("")
            .expiration(Date(timeIntervalSince1970: -60))
        XCTAssertNil(cleared.domainId)
        XCTAssertNil(cleared.descriptionText)
        XCTAssertEqual(cleared.contentTypeId, spotlightDefaultContentType)
        XCTAssertNil(cleared.thumbnailPNGBytes)
        XCTAssertNil(cleared.thumbnailURLString)
        XCTAssertEqual(cleared.expirationUnixSecs, -60)
        XCTAssertTrue(isOK(cleared.validate()))

        // Sub-second pre-epoch truncates toward zero like Rust's `Duration::as_secs`.
        XCTAssertEqual(SpotlightItem(id: "a", title: "b").expiration(Date(timeIntervalSince1970: -0.5)).expirationUnixSecs, 0)
        XCTAssertEqual(SpotlightItem(id: "a", title: "b").expiration(Date(timeIntervalSince1970: 12.9)).expirationUnixSecs, 12)
    }

    func testSpotlightItemValidationRejectsInvalidFields() {
        XCTAssertTrue(isInvalid(SpotlightItem(id: "", title: "Title").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "   \0 ", title: "Title").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "   ").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "Title").contentType("public.text extra").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "Title").thumbnailPNG(Array("not-a-png".utf8)).validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "Title").thumbnailURL("https://example.com/a.png").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "Title").thumbnailURL("relative/thumb.png").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "Title").thumbnailURL("file://").validate()))
        XCTAssertTrue(isInvalid(SpotlightItem(id: "id-1", title: "Title").thumbnailURL("/").validate()))
        XCTAssertTrue(isOK(SpotlightItem(id: "id-1", title: "Title").thumbnailURL("/tmp/icon.png").validate()))
        XCTAssertTrue(isOK(SpotlightItem(id: "id-1", title: "Title").thumbnailURL("file://localhost/tmp/icon.png").validate()))
        XCTAssertTrue(SpotlightError.invalid("x").description.contains("invalid Spotlight input"))
    }

    func testSpotlightFunctionsValidateArgumentsBeforePlatformDispatch() {
        let invalid = SpotlightItem(id: "", title: "Missing ID")
        XCTAssertTrue(isInvalid(Spotlight.index([invalid])))
        XCTAssertTrue(isInvalid(Spotlight.delete(["valid", "   "])))
        XCTAssertTrue(isInvalid(Spotlight.deleteDomain("   \0")))
    }

    func testHeadlessSpotlightIsUnavailableAndSucceedsAsNoOp() {
        XCTAssertTrue(Spotlight.headless(), "tests run headless")
        XCTAssertFalse(Spotlight.isAvailable)
        let item = SpotlightItem(id: "doc:1", title: "Hello").domain("com.example.docs")
        XCTAssertTrue(isOK(Spotlight.index([item])))
        XCTAssertTrue(isOK(Spotlight.delete(["doc:1"])))
        XCTAssertTrue(isOK(Spotlight.deleteDomain("com.example.docs")))
        XCTAssertTrue(isOK(Spotlight.deleteAll()))
    }

    #if !os(macOS)
    func testNonMacOSSpotlightIsUnsupportedNoOp() {
        Spotlight.headlessOverride = false
        defer { Spotlight.headlessOverride = nil }
        XCTAssertFalse(Spotlight.isAvailable)
        let item = SpotlightItem(id: "doc:1", title: "Hello").domain("com.example.docs")
        XCTAssertEqual(error(Spotlight.index([item])), .unsupported)
        XCTAssertEqual(error(Spotlight.index([])), .unsupported)
        XCTAssertEqual(error(Spotlight.delete(["doc:1"])), .unsupported)
        XCTAssertEqual(error(Spotlight.delete([String]())), .unsupported)
        XCTAssertEqual(error(Spotlight.deleteDomain("com.example.docs")), .unsupported)
        XCTAssertEqual(error(Spotlight.deleteAll()), .unsupported)
    }
    #endif

    private final class FakeGlue: SpotlightOpenGlue, @unchecked Sendable {
        private let lock = NSLock()
        private var _installed = false
        var installed: Bool { lock.withLock { _installed } }
        func handledElsewhere() -> Bool { false }
        func install() -> Bool { lock.withLock { _installed = true }; return true }
        func remove() { lock.withLock { _installed = false } }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func bump() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private func makeApp() -> App<[String]> {
        App(title: "spotlight", size: Vec2(120, 120), dark: false, state: [String]()) { _, _ in
            el().size(120, 120)
        }
    }

    func testOnSpotlightOpenBuffersAtLaunchWakesActiveWindowAndHandsOffOnDrop() {
        let inbox = SpotlightOpenInbox()
        let glue = FakeGlue()

        inbox.prepare(glue)
        XCTAssertTrue(glue.installed)
        XCTAssertTrue(inbox.tryReceive("doc:launch"), "buffered before window starts")

        // Two windows listen; the first started takes opens.
        let first = makeApp().onSpotlightOpen({ opened, id, _ in opened.append(id) }, inbox: inbox, glue: nil)
        let second = makeApp().onSpotlightOpen({ opened, id, _ in opened.append(id) }, inbox: inbox, glue: nil)
        let wakes = Counter()
        first.setupHook?(Waker { wakes.bump() })
        second.setupHook?(Waker {})
        inbox.settle(glue)
        XCTAssertTrue(glue.installed)

        let before = wakes.count
        XCTAssertTrue(inbox.tryReceive("doc:live"))
        XCTAssertEqual(wakes.count, before + 1)

        var state1: [String] = []
        var state2: [String] = []
        var tx = Tx()
        XCTAssertEqual(first.pollHook?(&state1, 0, &tx), true)
        XCTAssertEqual(state1, ["doc:launch", "doc:live"])
        XCTAssertEqual(first.pollHook?(&state1, 0, &tx), false, "drained queue reports no change")

        // Dropping the first window's listener hands opens to the second.
        XCTAssertTrue(inbox.hasListeners)
        inbox.dropFirstListenerForTesting()
        XCTAssertTrue(inbox.tryReceive("doc:handoff"))
        XCTAssertEqual(second.pollHook?(&state2, 0, &tx), true)
        XCTAssertEqual(state2, ["doc:handoff"])
        XCTAssertEqual(first.pollHook?(&state1, 0, &tx), false)
    }

    func testSettledSpotlightInboxWithoutListenerRemovesGlueAndReturnsFalse() {
        let inbox = SpotlightOpenInbox()
        let glue = FakeGlue()
        inbox.prepare(glue)
        XCTAssertTrue(glue.installed)
        inbox.settle(glue)
        XCTAssertFalse(glue.installed)
        XCTAssertFalse(inbox.tryReceive("doc:ignored"), "settled inbox with no listener reports unhandled")
    }

    func testOnSpotlightOpenChainsExistingSetupAndPollHooks() {
        let inbox = SpotlightOpenInbox()
        let setups = Counter()
        let app = makeApp()
            .setup { _ in setups.bump() }
            .poll { state, _, _ in state.append("poll"); return true }
            .onSpotlightOpen({ opened, id, _ in opened.append(id) }, inbox: inbox, glue: nil)
        app.setupHook?(Waker())
        XCTAssertEqual(setups.count, 1)
        XCTAssertTrue(inbox.tryReceive("doc:1"))
        var state: [String] = []
        var tx = Tx()
        XCTAssertEqual(app.pollHook?(&state, 0, &tx), true)
        XCTAssertEqual(state, ["poll", "doc:1"])
    }

    func testItemIdentifierExtractionFromActivityPayload() {
        let key = spotlightActivityIdKey
        XCTAssertEqual(Spotlight.itemIdentifier(activityType: spotlightActionType, userInfo: [key: "note:42"]), "note:42")
        // Non-Spotlight activity (universal link) ignored even with matching key.
        XCTAssertNil(Spotlight.itemIdentifier(activityType: "NSUserActivityTypeBrowsingWeb", userInfo: [key: "note:42"]))
        // Missing userInfo.
        XCTAssertNil(Spotlight.itemIdentifier(activityType: spotlightActionType, userInfo: nil))
        // Non-string value.
        XCTAssertNil(Spotlight.itemIdentifier(activityType: spotlightActionType, userInfo: [key: 7]))
        // Blank string.
        XCTAssertNil(Spotlight.itemIdentifier(activityType: spotlightActionType, userInfo: [key: "   "]))
        // Framework-provided action type / key with fallback to the literal key.
        XCTAssertEqual(
            Spotlight.itemIdentifier(activityType: "custom.action", userInfo: [key: "x"], actionType: "custom.action", activityIdKey: "customKey"),
            "x"
        )
    }

    #if os(macOS)
    func testMacOSContinueUserActivityEncodingAndPayloadExtraction() {
        #if arch(arm64)
        XCTAssertEqual(SpotlightActivity.continueUserActivityTypeEncoding, "B@:@@@?")
        #else
        XCTAssertEqual(SpotlightActivity.continueUserActivityTypeEncoding, "c@:@@@?")
        #endif
        XCTAssertTrue(SpotlightMacOS.isSpotlightActivityType(spotlightActionType))
        XCTAssertFalse(SpotlightMacOS.isSpotlightActivityType("NSUserActivityTypeBrowsingWeb"))
        XCTAssertEqual(SpotlightMacOS.actionType, spotlightActionType)
        XCTAssertEqual(SpotlightMacOS.activityIdKey, spotlightActivityIdKey)

        let good = NSUserActivity(activityType: spotlightActionType)
        good.userInfo = [spotlightActivityIdKey: "note:42"]
        XCTAssertEqual(SpotlightActivity.itemIdentifier(good), "note:42")

        let web = NSUserActivity(activityType: "NSUserActivityTypeBrowsingWeb")
        web.userInfo = [spotlightActivityIdKey: "note:42"]
        XCTAssertNil(SpotlightActivity.itemIdentifier(web))

        XCTAssertNil(SpotlightActivity.itemIdentifier(NSUserActivity(activityType: spotlightActionType)))

        let badType = NSUserActivity(activityType: spotlightActionType)
        badType.userInfo = [spotlightActivityIdKey: NSNumber(value: 7)]
        XCTAssertNil(SpotlightActivity.itemIdentifier(badType))

        let blank = NSUserActivity(activityType: spotlightActionType)
        blank.userInfo = [spotlightActivityIdKey: "   "]
        XCTAssertNil(SpotlightActivity.itemIdentifier(blank))
    }

    func testMacOSCoreSpotlightBuildsSearchableItemAttributes() {
        let item = SpotlightItem(id: "doc:99", title: "Release Checklist")
            .domain("com.example.docs")
            .description("Ship steps")
            .keywords(["release", "checklist"])
            .thumbnailPNG(samplePNG)
            .thumbnailURL("/tmp/thumb.png")
            .expiration(Date(timeIntervalSince1970: 1_800_000_000))
        let csItem = SpotlightMacOS.buildSearchableItem(item)
        XCTAssertEqual(csItem.uniqueIdentifier, "doc:99")
        XCTAssertEqual(csItem.domainIdentifier, "com.example.docs")
        XCTAssertEqual(csItem.attributeSet.title, "Release Checklist")
        XCTAssertEqual(csItem.attributeSet.contentDescription, "Ship steps")
        XCTAssertEqual(csItem.attributeSet.keywords, ["release", "checklist"])
        XCTAssertEqual(csItem.attributeSet.thumbnailData, Data(samplePNG))
        XCTAssertEqual(csItem.attributeSet.thumbnailURL?.path, "/tmp/thumb.png")
        XCTAssertEqual(csItem.expirationDate, Date(timeIntervalSince1970: 1_800_000_000))
    }
    #endif
}
