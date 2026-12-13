import Testing
@testable import Rune

@Suite("Accessible element selectors")
@MainActor
struct RoleQueryTests {
    @Test(arguments: [false, true])
    func contentNamesResolveUnkeyedButtons(native: Bool) throws {
        let rt = Runtime(state: 0, viewport: Vec2(260, 120), pixelScale: 1) { _, _ in
            col().sizeFull().child(
                el().size(140, 30).child(text("Save")).onPress { count in count += 1 }
            )
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        let item = try rt.findByRole(" BUTTON ", name: "Save")
        #expect(item.key == nil)
        #expect(item.role == .button)
        #expect(item.label == nil)
        #expect(item.accessibleName == "Save")
        #expect(rt.findAllByRole("group", name: "Save").isEmpty)
        #expect(rt.findAllByRole("button", name: "save").isEmpty)
        try rt.tryClickByRole("Button", name: "Save")
        #expect(rt.state == 1)
    }

    @Test func inlineAndStandaloneLinksAreIndependent() throws {
        let rt = Runtime<[String]>(state: [], viewport: Vec2(280, 140), pixelScale: 1) { _, _ in
            col().sizeFull().gap(8)
                .child(el().role(.link).size(140, 30).child(text("Documentation"))
                    .onPress { state in state.append("doc") })
                .child(text("Read docs here").size(220, 30)
                    .link(TextLink(5..<9, id: "docs-href"))
                    .onLink { state, id in state.append(id) })
        }
        _ = rt.renderFrame(at: 0)
        let element = try rt.findByRole("link", name: "Documentation")
        #expect(element.key == nil)
        #expect(element.accessibleName == "Documentation")
        let link = try rt.findByRole("link", name: "docs")
        #expect(link.role == .link && link.key == "docs-href")
        #expect(link.accessibleName == "docs")
        try rt.tryClickByRole("link", name: "Documentation")
        try rt.tryClickByRole("link", name: "docs")
        #expect(rt.state == ["doc", "docs-href"])
    }

    @Test func keyedScopeDisambiguatesRowsWithoutClickingOnFailure() throws {
        let rt = Runtime<[Int]>(state: [], viewport: Vec2(280, 180), pixelScale: 1) { _, _ in
            let rows: [El<[Int]>] = [1, 2, 3].map { row in
                col().key("row-\(row)").size(260, 40).child(
                    el().size(120, 28).child(text("Delete")).onPress { state in state.append(row) }
                )
            }
            return col().key("table").sizeFull().children(rows)
        }
        _ = rt.frame(at: 0)
        let items = rt.findAllByRole("button", name: "Delete")
        #expect(items.count == 3)
        #expect(items.allSatisfy { $0.accessibleName == "Delete" })
        do {
            _ = try rt.findByRole("button", name: "Delete")
            Issue.record("Expected an ambiguous selector")
        } catch {
            guard case let .ambiguous(role, name, within, candidates) = error else { throw error }
            #expect(role == "button" && name == "Delete" && within == nil)
            #expect(candidates.count == 3)
            #expect(error.description.contains("matched 3 elements"))
            for i in 1...3 { #expect(candidates[i - 1].contains("row-\(i)")) }
        }
        do {
            try rt.tryClickByRole("button", name: "Delete")
            Issue.record("Ambiguous selector produced a click")
        } catch {
            guard case let .ambiguous(_, candidates) = error else { throw error }
            #expect(candidates.count == 3)
        }
        #expect(rt.state.isEmpty)
        let second = try rt.findByRoleIn("row-2", role: "button", name: "Delete")
        #expect(second.path.contains("row-2"))
        #expect(rt.findAllByRoleIn("table/row-2", role: "button", name: "Delete").count == 1)
        #expect(rt.findAllByRoleIn("row-9", role: "button", name: "Delete").isEmpty)
        try rt.tryClickByRoleIn("table/row-2", role: "button", name: "Delete")
        #expect(rt.state == [2])
        let handled = try rt.accessibilityActionByRoleIn("row-1", role: "button", name: "Delete", action: .press)
        #expect(handled)
        #expect(rt.state == [2, 1])
    }

    private struct Form {
        var email = TextEdit("private@example.com")
        var secret = TextEdit("hidden")
    }

    @Test func labelsReferencesHelpAndSecureNames() throws {
        let rt = Runtime(state: Form(), viewport: Vec2(300, 230), pixelScale: 1) { _, _ in
            col().sizeFull().gap(6)
                .child(el().key("override-btn").role(.button).label("Save draft")
                    .size(120, 28).child(text("Save")))
                .child(text("Email address").key("email-label"))
                .child(textInput(key: "email", \Form.email).singleLine().size(180, 28).labelledBy("email-label"))
                .child(el().key("close").role(.button).help("Close panel").size(28, 28))
                .child(textInput(key: "pw", \Form.secret).singleLine().secure().label("Password").size(180, 28))
        }
        _ = rt.renderFrame(at: 0)
        let label = try rt.findByRole("button", name: "Save draft")
        #expect(label.key == "override-btn")
        #expect(rt.findAllByRole("button", name: "Save").isEmpty)
        let named = try rt.findByRole("textbox", name: "Email address")
        #expect(named.accessibleName == "Email address")
        #expect(rt.findAllByRole("text-input", name: "Email address").count == 1)
        #expect(rt.findAllByRole("textbox", name: "private@example.com").isEmpty)
        let help = try rt.findByRole("button", name: "Close panel")
        #expect(help.key == "close")
        #expect(rt.element(byKey: "close")?.accessibleName == "Close panel")
        let pw = try #require(rt.element(byKey: "pw"))
        #expect(pw.accessibleName == nil)
        #expect(rt.findAllByRole("textbox", name: "Password").isEmpty)
        #expect(ElementInfo.stub("stub").accessibleName == nil)
    }

    private struct Modal {
        var shown = false
        var clicks = 0
    }

    @Test func focusActionMissingAndModalVisibility() throws {
        let rt = Runtime(state: Modal(), viewport: Vec2(280, 220), pixelScale: 1) { state, _ in
            var root: El<Modal> = col().sizeFull().gap(6)
                .child(el().role(.button).label("Apply").size(140, 28).onPress { s in s.clicks += 1 })
                .child(el().role(.button).label("Static").size(140, 28))
                .child(el().role(.button).label("Hidden").a11yHidden().size(140, 28))
            if state.shown {
                root = root.child(col().key("sheet").size(180, 70).modalTrap()
                    .child(el().label("OK").size(100, 30).onPress { s in s.clicks += 10 }))
            }
            return root
        }
        _ = rt.frame(at: 0)
        do {
            _ = try rt.findByRole("button", name: "Missing")
            Issue.record("Expected a missing-target error")
        } catch {
            guard case .notFound = error else { throw error }
            #expect(error.description.contains("Missing"))
        }
        #expect(rt.findAllByRole("button", name: "Hidden").isEmpty)
        try rt.tryFocusByRole("button", name: "Apply")
        let focused = try rt.findByRole("button", name: "Apply")
        #expect(focused.focused)
        do {
            try rt.tryFocusByRole("button", name: "Static")
            Issue.record("Static control received focus")
        } catch {
            guard case .notFocusable = error else { throw error }
        }
        let handled = try rt.accessibilityActionByRole("button", name: "Apply", action: .press)
        #expect(handled)
        _ = rt.frame(at: rt.currentTime + 0.02)
        #expect(rt.state.clicks == 1)
        rt.update(at: rt.currentTime) { state, _ in state.shown = true }
        _ = rt.frame(at: rt.currentTime + 0.02)
        #expect(rt.findAllByRole("button", name: "Apply").isEmpty)
        try rt.tryClickByRoleIn("sheet", role: "button", name: "OK")
        #expect(rt.state.clicks == 11)
    }

    @Test func blankInlineLabelsStayBlankAndDoNotUseHelp() throws {
        let rt = Runtime(state: 0, viewport: Vec2(280, 140), pixelScale: 1) { _, _ in
            col().sizeFull().gap(6)
                .child(text("Read docs here").link(TextLink(5..<9, id: "empty", label: "", help: "Open docs")))
                .child(text("Read guide here").link(TextLink(5..<10, id: "space", label: " ", help: "Guide help")))
                .child(text("Go   now").link(TextLink(2..<5, id: "blank", help: "Blank help")))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "empty")?.accessibleName == "")
        #expect(rt.element(byKey: "space")?.accessibleName == " ")
        #expect(rt.element(byKey: "blank")?.accessibleName == "   ")
        let space = try rt.findByRole("link", name: " ")
        #expect(space.key == "space")
        let blank = try rt.findByRole("link", name: "   ")
        #expect(blank.key == "blank")
        for rejected in ["", "docs", "Open docs", "guide", "Guide help", "Blank help"] {
            #expect(rt.findAllByRole("link", name: rejected).isEmpty)
        }
    }

    @Test func namesRetainExactUnicodeSpellingAndScopeIncludesSelf() throws {
        let rt = Runtime(state: 0, viewport: Vec2(220, 110), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("first").role(.button).size(120, 26).label("é"))
                .child(el().key("second").role(.button).size(120, 26).label("e\u{301}"))
        }
        _ = rt.frame(at: 0)
        let first = try rt.findByRoleIn("first", role: "button", name: "é")
        let second = try rt.findByRole("button", name: "e\u{301}")
        #expect(first.key == "first")
        #expect(second.key == "second")
    }
}
