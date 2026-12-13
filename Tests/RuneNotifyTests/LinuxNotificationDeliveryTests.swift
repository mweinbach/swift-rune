import Testing
@testable import RuneNotify

@Suite("Freedesktop notification identity and retention")
struct LinuxNotificationDeliveryTests {
    @Test func themedNamesOverrideFileIconsAndRejectFilenames() {
        for valid in ["org.example.Rune", "dialog-question-symbolic", "a_b+C", String(repeating: "a", count: 255)] {
            #expect(LinuxNotificationFormat.isValidThemedIconName(valid))
            #expect(LinuxNotificationFormat.fdoAppIcon(iconName: valid, iconPath: "/app/icon.ico") == valid)
            #expect(LinuxNotificationFormat.fdoAppIcon(iconName: nil, iconPath: valid) == valid)
        }
        for invalid in ["", ".a", "-b", "c.", "a..b", "A.ICO", "ab.pNg", "name.EXE", "x.svgz", "x\0y",
                        "😀", "../icon", "x y", "https://host", "file:///app/x.ico", String(repeating: "d", count: 256)] {
            #expect(!LinuxNotificationFormat.isValidThemedIconName(invalid))
            let found = LinuxNotificationFormat.fdoAppIcon(iconName: invalid, iconPath: "/app/icon") { _ in true }
            #expect(found == "")
        }
    }

    @Test func onlyLocalAbsolutePathsAndSafeFileURIsAreAccepted() {
        func icon(_ raw: String, exists: Bool = true) -> String {
            LinuxNotificationFormat.fdoAppIcon(iconName: nil, iconPath: raw) { _ in exists }
        }
        #expect(icon("/app/logo.PNG") == "/app/logo.PNG")
        #expect(icon("/app/logo.PNG", exists: false) == "")
        #expect(icon("file:///app/icon.png") == "file:///app/icon.png")
        #expect(icon("file:///app/icon.png", exists: false) == "")
        #expect(icon("file:///app/My%20Logo.png", exists: false) == "file:///app/My%20Logo.png")
        for invalid in ["/", "./foo", "/../file", "/dir/../logo.png", "/app/icon\0", "/dir/\nlogo",
                        "file://remote/icon.png", "file:///a/..", "file:///a/%", "file:///a/%X0",
                        "file:///a/%00", "file:///a/%7F", "file:///a/%2e%2E", "file:///a/%2f",
                        "file:///a/%5C", "file:///C:\\foo", "/" + String(repeating: "a", count: 4096)] {
            #expect(icon(invalid) == "")
        }
    }

    @Test func serverIDsAreUniquePerOwnerAndReplacementEvictsInOrder() {
        let first = LinuxNotificationServerID(owner: ":1", number: 1)
        let second = LinuxNotificationServerID(owner: ":1", number: 2)
        let other = LinuxNotificationServerID(owner: ":2", number: 1)
        var shown = LinuxFdoShown(capacity: 2)
        shown.record(.init(id: "a", title: "one"), server: first)
        shown.record(.init(id: "b", title: "two"), server: second)
        shown.record(.init(id: "c", title: "three"), server: first)
        #expect(shown.server(for: "a") == nil && shown.server(for: "b") == second)
        shown.record(.init(id: "d", title: "four"), server: other)
        #expect(shown.server(for: "b") == nil)
        #expect(shown.server(for: "c") == first && shown.server(for: "d") == other)
        shown.forget(owner: ":1")
        #expect(shown.server(for: "c") == nil && shown.server(for: "d") == other)
        shown.remove(other)
        #expect(shown.server(for: "d") == nil)
        var none = LinuxFdoShown(capacity: 0)
        none.record(.init(id: "a", title: "one"), server: first)
        #expect(none.server(for: "a") == nil)
    }

    @Test func tokensAttachToOneClickAndDoNotSurviveReplacement() {
        let server = LinuxNotificationServerID(owner: ":1", number: 42)
        var shown = LinuxFdoShown()
        let note = Notification(id: "a", title: "Message")
            .action(id: "default", label: "Check")
            .reply(id: "reply", placeholder: "Reply", label: "Send")
        shown.record(note, server: server)
        shown.setToken("next", for: server)
        let click = shown.takeClick(server: server, key: "rune-0")
        #expect(click?.activationToken == "next" && click?.action == "default")
        #expect(shown.takeClick(server: server, key: "default")?.activationToken == nil)
        shown.setToken("stale", for: server)
        shown.record(note, server: server)
        let reply = shown.takeClick(server: server, key: "", reply: "hello")
        #expect(reply?.action == "reply" && reply?.input(for: "reply") == "hello")
        #expect(reply?.activationToken == nil)
        #expect(shown.takeClick(server: server, key: "rune-99") == nil)
    }
}
