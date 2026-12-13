import Dispatch
import Foundation
import Rune
import Testing
@testable import OpenCodeTheme

@Suite("OpenCode runtime provider and file icon packs")
struct IconPackTests {
    private typealias Providers = OpenCodeProviderIcons
    private typealias Files = OpenCodeFileIcons
    private let shape = "<path d=\"M0 0h8v8z\" fill=\"currentColor\"/>"

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private func definition(_ body: String) throws -> String {
        let mark = OpenCodeIconData(name: "dynamic", viewBox: 24, body: body, svgIcon: .init(body: body))
        return try json(IconPack.Definition(mark))
    }

    /// FNV-1a over Rune 132f834ae ordered names, little-endian f32 and SVG bytes.
    private func fingerprint(_ icons: [OpenCodeIconData]) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func consume(_ byte: UInt8) {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        for icon in icons {
            icon.name.utf8.forEach(consume)
            consume(0)
            for shift in stride(from: 0, through: 24, by: 8) {
                consume(UInt8(truncatingIfNeeded: icon.viewBox.bitPattern >> shift))
            }
            icon.body.utf8.forEach(consume)
            consume(0)
        }
        return hash
    }

    @Test func orderedBundledArtAndNamesMatchRust() throws {
        #if OpenCodeSlimWebIcons
        #expect(fingerprint(Files.allData) == 0x48a3e8a644678cbe)
        #expect(fingerprint(Providers.allData) == 0x311e791bfe75d03b)
        #else
        #expect(fingerprint(Files.allData) == 0xc564be2aac363783)
        #expect(fingerprint(Providers.allData) == 0x5a98735274fa21e9)
        #endif
        for mark in Providers.allData + Files.allData {
            #expect(mark.svgIcon.name == mark.name)
            #expect(mark.svgIcon.viewBox == mark.viewBox && mark.body == mark.svgIcon.body)
            var validator = IconPackSVG(mark.body)
            let paths = try validator.validate(mark.name)
            #expect(paths == mark.svgIcon.paths, "\(mark.name)")
        }
        for name in Providers.coreNames {
            #expect(Providers.named(name)?.name == name)
        }
        #expect(Providers.fallback.name == "synthetic")
        #expect(Files.file("test.unknown-extension").name == "document")
        #expect(Files.folder("test.unknown-folder").name == "folder")
        #expect(Files.folder("test.unknown-folder", expanded: true).name == "folder-open")
    }

    @Test func forwardAliasesUseDefinitionsAndBundledMarksWithoutOverwritingThem() throws {
        let pack = """
        {
          "pack-beta": "pack-alpha",
          "pack-gamma": "pack-beta",
          "pack-alpha": \(try definition(shape)),
          "pack-top": "pack-mid",
          "pack-mid": "synthetic",
          "synthetic": \(try definition(shape))
        }
        """
        #expect(try OpenCodeTheme.registerProviderIconsJSON(pack) == 5)
        #expect(Providers.hasRegisteredPack())
        #expect(try Providers.registerProviderIconsJSON(pack) == 0)
        for id in ["pack-alpha", "pack-beta", "pack-gamma"] {
            let mark = try #require(Providers.named(id))
            #expect(mark.name == id)
            #expect(mark.body == shape)
            #expect(mark.paths == ["M0 0h8v8z"])
            #expect(mark.viewBox == 24)
        }
        #expect(Providers.named("pack-top")?.body == Providers.fallback.body)
        #expect(Providers.named("pack-mid")?.paths == Providers.fallback.paths)
        #expect(Providers.named("synthetic")?.body != shape)
        #expect(try Providers.registerProviderIconsJSON(#"{"pack-next":"pack-gamma"}"#) == 1)
        #expect(Providers.providerData(for: "pack-next")?.body == shape)
        #expect(try Providers.registerProviderIconsJSON(#"{"pack-alpha":"synthetic"}"#) == 0)
        #expect(Providers.byName("pack-alpha")?.body == shape)
    }

    @Test func invalidSVGOrAliasesRejectTheWholePack() throws {
        let bad = [
            "", "\u{0}", "not a shape", "<g/>", "<circle/>text", "<path/>",
            "<path d='M'/>", "<path d='M0 0L'/>", "<path d='M0 0A1 1 0 2 0 1 1'/>",
            "<path d='L1 1'/>", "<path d='M0 0L1e999 0'/>", "<path d='M0 0Z2'/>",
            "<script/><circle/>", "<g><rect/>", "<mask><rect/></g>", "<g><circle/></g >!",
            "<rect width=6/>", "<circle OnClick='no'/>", "<use xlink:href='https://invalid/'/>",
            "<use href='bad'/>", "<!--comment--><rect/>", "<?xml?><rect/>", "<circle a='unterminated>",
            String(repeating: "<g>", count: 33) + "<rect/>" + String(repeating: "</g>", count: 33),
            shape + String(repeating: " ", count: IconPack.maxBody),
        ]
        for body in bad {
            let entry = try definition(body)
            let pack = "{\"pack-invalid\":\(entry)}"
            #expect(throws: IconPackError.self) { try Providers.registerProviderIconsJSON(pack) }
            #expect(throws: IconPackError.self) { try Files.registerFileIconsJSON("{\"icons\":\(pack)}") }
        }
        for pack in [
            "not JSON", "[]", #"{"": "synthetic"}"#, #"{"a":42}"#, #"{"a":""}"#,
            #"{"a":"b","b":"a"}"#, #"{"a":"a"}"#, #"{"a":{"body":"<circle/>"}}"#,
            #"{"a":{"view":false,"body":"<circle/>"}}"#,
            #"{"a":{"view":-1,"body":"<circle/>"}}"#,
            #"{"a":{"view":0,"body":"<circle/>"}}"#,
            #"{"a":{"view":16385,"body":"<circle/>"}}"#,
            "{\"pack-before-error\":\(try definition(shape)),\"pack-ref\":\"absent\"}",
            try json([String(repeating: "é", count: 65): "synthetic"]),
        ] {
            #expect(throws: IconPackError.self) { try Providers.registerProviderIconsJSON(pack) }
        }
        #expect(Providers.named("pack-invalid") == nil)
        #expect(Providers.named("pack-before-error") == nil)
        let valid = #"<defs><path id='p' d='M0 0h2'/></defs><use href=' #p'/>"#
        #expect(try Providers.registerProviderIconsJSON("{\"pack-reference\":\(try definition(valid))}") == 1)
        var links: [String: String] = [:]
        for i in (0...64).reversed() { links["pack-link-\(i)"] = i == 64 ? "synthetic" : "pack-link-\(i + 1)" }
        let invalidChain = try json(links)
        #expect(throws: IconPackError.self) { try Providers.registerProviderIconsJSON(invalidChain) }
        #expect(Providers.named("pack-link-64") == nil)
        links.removeValue(forKey: "pack-link-0")
        #expect(try Providers.registerProviderIconsJSON(json(links)) == 64)
    }

    @Test func fileNamesTakePriorityOverCompoundSuffixesAndFolderAliases() throws {
        let pack = """
        {
          "icons": {"pack-doc": \(try definition(shape)), "document": \(try definition(shape))},
          "fileNames": {"EXACT.special.pkg-test": "folder", "PackFile": "pack-doc"},
          "fileExtensions": {"SPECIAL.pkg-test": "pack-doc", "pkg-test": "folder-open"},
          "folderNames": {".PaCkSrc": ["pack-doc", "folder-open"], "__packTemp__": ["document", "pack-doc"]}
        }
        """
        #expect(try OpenCodeTheme.registerFileIconsJSON(pack) == 1)
        #expect(Files.hasRegisteredPack())
        #expect(try Files.registerFileIconsJSON(pack) == 0)
        #expect(Files.file("path/to/PackFile").name == "pack-doc")
        #expect(Files.file("exact.special.pkg-test").name == "folder")
        #expect(Files.file("path\\X.SPECIAL.PKG-TEST").name == "pack-doc")
        #expect(Files.file("file.pkg-test").name == "folder-open")
        #expect(Files.file("PKG-TEST").name == "folder-open")
        #expect(Files.folder("path/packSRC/").name == "pack-doc")
        #expect(Files.folder(".packSRC", expanded: true).name == "folder-open")
        #expect(Files.folder("/packtemp", expanded: true).name == "pack-doc")
        #expect(Files.byName("document")?.body != shape)
        let mapping = #"{"fileNames":{"packfile":"folder","other-file":"pack-doc"}}"#
        #expect(try Files.registerFileIconsJSON(mapping) == 0)
        #expect(Files.file("packfile").name == "pack-doc")
        #expect(Files.file("OTHER-FILE").name == "pack-doc")
    }

    @Test func filePacksValidateBeforeInstallingMappings() throws {
        for input in [
            "?", "[]", #"{"icons":null}"#, #"{"icons":[]}"#, #"{"icons":{"x":3}}"#,
            #"{"fileNames":{"":"folder"}}"#, #"{"fileNames":{"a":""}}"#,
            #"{"fileExtensions":[]}"#, #"{"fileExtensions":{"x":"missing"}}"#,
            #"{"folderNames":{"x":"folder"}}"#, #"{"folderNames":{"x":["folder"]}}"#,
            #"{"folderNames":{"x":["folder","missing"]}}"#,
            #"{"folderNames":{"x":["folder","folder-open","folder"]}}"#,
            "{\"icons\":{\"pack-staged\":\(try definition(shape))}, \"fileNames\":{\"a\":\"pack-staged\",\"b\":\"missing\"}}",
        ] {
            #expect(throws: IconPackError.self) { try Files.registerFileIconsJSON(input) }
        }
        #expect(Files.byName("pack-staged") == nil)
        #expect(Files.byFileName("a") == nil)
        let expanded = String(repeating: "İ", count: 44)
        let tooLong = try json(["fileNames": [expanded: "document"]])
        #expect(throws: IconPackError.self) { try Files.registerFileIconsJSON(tooLong) }
    }

    @Test func capsApplyAcrossMultipleRegistrationsWithoutPartialWrites() throws {
        let providers = IconPack.Registry(IconPack.Table())
        let files = IconPack.Registry(Files.State())
        let tooLarge = String(repeating: " ", count: IconPack.maxBytes + 1)
        #expect(throws: IconPackError.self) { try Providers.register(tooLarge, into: providers) }
        #expect(throws: IconPackError.self) { try Files.register(tooLarge, into: files) }

        let aliases = Dictionary(uniqueKeysWithValues: (0..<1_024).map { ("alias-\($0)", "synthetic") })
        #expect(try Providers.register(json(aliases), into: providers) == 1_024)
        #expect(try Providers.register(json(aliases), into: providers) == 0)
        #expect(throws: IconPackError.self) { try Providers.register(#"{"extra":"synthetic"}"#, into: providers) }
        #expect(providers.snapshot.icons.count == 1_024)

        let mappings = Dictionary(uniqueKeysWithValues: (0..<2_048).map { ("file-\($0)", "document") })
        let mappingOnly = try json(["fileNames": mappings])
        #expect(try Files.register(mappingOnly, into: files) == 0)
        #expect(files.snapshot.mappings == 2_048)
        #expect(try Files.register(mappingOnly, into: files) == 0)
        let mapped = "{\"icons\":{\"new\":\(try definition(shape))},\"fileExtensions\":{\"extra\":\"new\"}}"
        #expect(throws: IconPackError.self) { try Files.register(mapped, into: files) }
        #expect(files.snapshot.table.icons.isEmpty && files.snapshot.suffixes.isEmpty)

        let body = shape + String(repeating: " ", count: IconPack.maxBody - shape.utf8.count)
        let mark = try definition(body)
        let bytes = IconPack.Registry(IconPack.Table())
        let many = (0..<31).map { "\"item-\($0)\":\(mark)" }.joined(separator: ",")
        #expect(try Providers.register("{\(many)}", into: bytes) == 31)
        let oldBytes = bytes.snapshot.bytes
        #expect(throws: IconPackError.self) { try Providers.register("{\"over\":\(mark)}", into: bytes) }
        #expect(bytes.snapshot.icons.count == 31 && bytes.snapshot.bytes == oldBytes)
    }

    @Test func concurrentReadersOnlySeeCompletePacks() {
        let registry = IconPack.Registry(IconPack.Table())
        DispatchQueue.concurrentPerform(iterations: 24) { i in
            let pack = "{\"a-\(i)\":\"b-\(i)\",\"b-\(i)\":\"synthetic\"}"
            #expect((try? Providers.register(pack, into: registry)) == 2)
            let snapshot = registry.snapshot
            #expect(snapshot.icons.count.isMultiple(of: 2))
            #expect(snapshot.icons["a-\(i)"]?.body == Providers.fallback.body)
        }
        #expect(registry.snapshot.icons.count == 48)
    }

    #if !OpenCodeSlimWebIcons
    @Test func fullCatalogExportUsesAliasesAndRoundTripsWithoutShadowing() throws {
        let body = try #require(Providers.named("lucidquery")?.body)
        #expect(body.utf8.count < 2_048)
        let providerPack = Providers.exportExtraJSON()
        let marks = try #require(try JSONSerialization.jsonObject(with: Data(providerPack.utf8)) as? [String: Any])
        #expect(marks.count == 88)
        #expect(marks["chutes"] as? String == "synthetic")
        #expect(marks["kimi-for-coding"] as? String == "moonshotai")
        let providerState = IconPack.Registry(IconPack.Table())
        #expect(try Providers.register(providerPack, into: providerState) == 0)
        #expect(providerState.snapshot.icons.isEmpty)

        #expect(Files.file("types.d.ts").name == "typescript-def")
        #expect(Files.file("format.ts").name == "typescript")
        #expect(Files.file("package.json").name == "nodejs")
        #expect(Files.file("src/main.rs").name == "rust")
        #expect(Files.folder("src").name == "folder-src")
        #expect(Files.folder("src", expanded: true).name == "folder-src-open")
        #expect(Files.folder("github").name == "folder-github")
        let filePack = Files.exportExtraJSON()
        let fields = try #require(try JSONSerialization.jsonObject(with: Data(filePack.utf8)) as? [String: [String: Any]])
        #expect(fields["icons"]?.count == 311)
        #expect(fields["fileNames"]?.count == 106)
        #expect(fields["fileExtensions"]?.count == 125)
        #expect(fields["folderNames"]?.count == 174)
        let fileState = IconPack.Registry(Files.State())
        #expect(try Files.register(filePack, into: fileState) == 0)
        #expect(fileState.snapshot.table.icons.isEmpty && fileState.snapshot.mappings == 0)
    }
    #else
    @Test func slimModeUsesFallbackUntilRegistration() throws {
        #expect(Providers.named("302ai") == nil)
        #expect(Providers.named("minimax") == nil)
        #expect(Files.file("special.pack-slim").name == "document")
        #expect(Files.folder("pack-slim").name == "folder")
        let provider = "{\"minimax\":\(try definition(shape)),\"minimax-cn\":\"minimax\"}"
        #expect(try Providers.registerProviderIconsJSON(provider) == 2)
        #expect(Providers.named("minimax-cn")?.body == shape)
        let file = """
        {"icons":{"pack-slim":\(try definition(shape))},
         "fileExtensions":{"pack-slim":"pack-slim"},
         "folderNames":{"pack-slim":["pack-slim","document"]}}
        """
        #expect(try Files.registerFileIconsJSON(file) == 1)
        #expect(Files.file("special.pack-slim").name == "pack-slim")
        #expect(Files.folder("pack-slim").name == "pack-slim")
        #expect(Files.folder("pack-slim", expanded: true).name == "document")
    }
    #endif
}

extension IconPackTests {
    @Test func streamedFilesResolveLaterIconsAndHonorSourceOrder() throws {
        let state = IconPack.Registry(Files.State())
        let pack = #"""
        {
            "extra": {"skip": [1, 2, {"flag": true}]},
            "fileExtensions": {"strx": "document", "STRX": "stream-ext-icon"},
            "folderNames": {"StreamDir": ["stream-ext-icon", "folder-open"]},
            "icons": {"stream-ext-icon": {"body": "<path d=\"M0 0h16v16H0Z\"/>", "view": 16}}
        }
        """#
        #expect(try Files.register(pack, into: state) == 1)
        #expect(state.snapshot.mappings == 2)
        #expect(state.snapshot.suffixes["strx"]?.name == "stream-ext-icon")
        #expect(state.snapshot.folders["streamdir"]?.closed.name == "stream-ext-icon")
        #expect(state.snapshot.folders["streamdir"]?.open.name == "folder-open")
        for bad in [#"{"icons": {}} junk"#, #"{"folderNames":{"bad":["folder","folder-open","extra"]}}"#] {
            #expect(throws: IconPackError.self) { try Files.register(bad, into: state) }
        }
        #expect(state.snapshot.mappings == 2)
    }

    @Test func streamedProvidersValidateEscapesDuplicatesAndAliases() throws {
        let state = IconPack.Registry(IconPack.Table())
        let pack = #"""
        {
            "stream-esc": {"view": 32, "body": "<path d=\"M0 0h2v2H0Z\"/>"},
            "stream-esc": {
                "extra": [1, true, false, null, {"nested": "ignored"}],
                "body": "\u003cpath d=\"M1 1h10v10H1Z\"/\u003e",
                "view": 1.6e1
            },
            "stream-\uD834\uDD1E": "synthetic",
            "stream-𝄞": "stream-esc"
        }
        """#
        #expect(try Providers.register(pack, into: state) == 2)
        let icons = state.snapshot.icons
        #expect(icons["stream-esc"]?.viewBox == 16)
        #expect(icons["stream-esc"]?.body == #"<path d="M1 1h10v10H1Z"/>"#)
        #expect(icons["stream-𝄞"]?.body == icons["stream-esc"]?.body)
        #expect(icons["stream-𝄞"]?.svgIcon.paths == ["M1 1h10v10H1Z"])
    }

    @Test func invalidJSONInIgnoredFieldsRejectsTheWholePack() throws {
        let state = IconPack.Registry(IconPack.Table())
        func pack(_ value: String) -> String {
            #"{"test-stream":{"body":"<path d=\"M0 0h1\"/>","view":16,"meta":\#(value)}}"#
        }
        for token in ["01", "-01", "+1", "1.", "1e+", "1e1000", "NaN", "truth", "falsee",
                      "[1,]", #"{"key": null,}"#, #""\uD800""#, #""\uDC00""#, #""\uD800\u0041""#,
                      #""\u00xx""#, #""\x""#, "\"\u{1f}\"", String(repeating: "[", count: 129) + String(repeating: "]", count: 129)] {
            #expect(throws: IconPackError.self) { try Providers.register(pack(token), into: state) }
        }
        #expect(throws: IconPackError.self) { try Providers.register(pack("null") + " …", into: state) }
        #expect(throws: IconPackError.self) {
            try Providers.register(#"{"a":{"view":0,"view":16,"body":"<path d=\"M0 0h1\"/>"}}"#, into: state)
        }
        #expect(state.snapshot.icons.isEmpty)
        let limit = String(repeating: "[", count: 127) + "-5.0E-1" + String(repeating: "]", count: 127)
        #expect(try Providers.register(pack(limit), into: state) == 1)
    }
}
