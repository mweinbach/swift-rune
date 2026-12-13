import Testing
@testable import Rune

@Suite("Virtual row keys emitted from temporary storage")
struct VirtualRowsKeyWithTests {
    private enum Source: CaseIterable { case value, emit, bytes, erased }
    private func runtime(_ keys: [String], _ source: Source, append: Bool = false) -> Runtime<[String]> {
        Runtime(state: keys, viewport: Vec2(280, 200), pixelScale: 1) { keys, _ in
            let rows: El<[String]> = col().key("rows").wFull().growth().virtualRowsAppendOnly(append)
            let build: ([String], Int) -> El<[String]> = { _, _ in el().wFull().h(20) }
            let list: El<[String]>
            switch source {
            case .value:
                list = rows.virtualRows(count: keys.count, estimatedRowHeight: 20,
                                        byteExactKeys: true, key: { $0[$1] }, build: build)
            case .emit:
                list = rows.virtualRowsKeyWith(count: keys.count, estimatedRowHeight: 20,
                                               byteExactKeys: true, key: { $2($0[$1]) }, build: build)
            case .bytes:
                list = rows.virtualRowsKeyWith(count: keys.count, estimatedRowHeight: 20,
                                               byteExactKeys: true, keyUTF8: { items, i, emit in
                    var key = items[i]
                    key.withUTF8 { emit($0) }
                }, build: build)
            case .erased:
                list = rows.virtualRowsKeyWithErased(count: keys.count, estimatedRowHeight: 20,
                                                     byteExactKeys: true, key: {
                    $2($0.downcast([String].self)[$1])
                }, build: { build($0.downcast([String].self), $1) })
            }
            return col().key("scroll").sizeFull().scrollY(stickBottom: false).child(list)
        }
    }

    private func compare(_ runtimes: [Runtime<[String]>], at t: Double) throws {
        for rt in runtimes {
            for i in 0...8 { _ = rt.frame(at: t + Double(i) / 120) }
        }
        let first = runtimes[0]
        let expected = try #require(first.virtualLists.values.first)
        for rt in runtimes.dropFirst() {
            let list = try #require(rt.virtualLists.values.first)
            #expect(list.lastKeys == expected.lastKeys)
            #expect(list.lastMountedRange == expected.lastMountedRange)
            #expect(list.computeOffsets(estimated: 20).total == expected.computeOffsets(estimated: 20).total)
            for i in list.lastMountedRange {
                let key = rt.state[i]
                let actual = try #require(rt.element(byKey: key))
                #expect(actual.rect == first.element(byKey: key)?.rect)
            }
        }
    }

    @Test func shortAndLongKeysPreserveIdentityWhenMoved() throws {
        let ids = ["r", "K", "\u{212A}", "é", "e\u{301}", "~utf8~c3a9"] +
            [14, 15, 16, 21, 22, 23, 127].map { String(repeating: "a", count: $0) } +
            (0..<300).map { $0.isMultiple(of: 17) ? "spilled-long-virtual-row-key-\($0)" : "r\($0)" }
        let runtimes = Source.allCases.map { runtime(ids, $0) }
        try compare(runtimes, at: 0)
        let before = try #require(runtimes.last?.virtualLists.values.first?.lastKeys)
        for rt in runtimes { rt.update(at: 0.1) { _, tx in tx.instant() } }
        try compare(runtimes, at: 0.1)
        let after = try #require(runtimes.last?.virtualLists.values.first?.lastKeys)
        before.withUnsafeBufferPointer { a in
            after.withUnsafeBufferPointer { b in
                #expect(a.baseAddress == b.baseAddress)
            }
        }
        for rt in runtimes {
            rt.update(at: 0.2) { ids, tx in
                ids.swapAt(3, 4)
                ids.swapAt(8, ids.count - 1)
                ids[10] = "replacement-long-identity"
                tx.instant()
            }
        }
        try compare(runtimes, at: 0.2)
        for rt in runtimes {
            let list = try #require(rt.virtualLists.values.first)
            for (i, key) in rt.state.enumerated() { #expect(list.rowPlaces.index(ofAuthoredKey: key) == i) }
            rt.update(at: 0.3) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 1_280) }
        }
        try compare(runtimes, at: 0.3)
    }

    @Test func appendOnlyAndBrokenPrefixFallback() throws {
        let ids = (0..<80).map { "r\($0)" }
        let runtimes = Source.allCases.map { runtime(ids, $0, append: true) }
        try compare(runtimes, at: 0)
        for rt in runtimes {
            rt.update(at: 0.1) { ids, _ in ids += ["first-long-extra-key", "second-long-extra-key"] }
        }
        try compare(runtimes, at: 0.1)
        for rt in runtimes {
            rt.update(at: 0.2) { ids, _ in ids[0] = "changed-0"; ids.append("last") }
        }
        try compare(runtimes, at: 0.2)
        for rt in runtimes { #expect(rt.virtualLists.values.first?.lastKeys.first == "changed-0") }
    }

    @Test func liftedUTF8ProviderReadsTheCurrentChildAndKeepsTheFallback() throws {
        let list: El<String> = col().virtualRowsKeyWith(count: 2, estimatedRowHeight: 20, keyUTF8: { state, _, emit in
            var key = state
            key.withUTF8(emit)
        }) { _, _ in el().h(20) }
        var current: String? = "first"
        let lifted: El<Void> = list.liftHandlers(isValid: { current != nil }, get: { current }, set: { current = $0 })
        let source = try #require(lifted.virtualRowsSource)
        guard case .utf8 = source.keySource else { Issue.record("Lost UTF-8 callback"); return }
        #expect(source.key((), 1) == "first")
        current = "second-long-supplied-key"
        #expect(source.storageKey((), 0, matching: current) == nil)
        current = nil
        #expect(source.key((), 1) == "vrow-1")
    }

    @Test(arguments: [false, true])
    func borrowedKeysMatchOwnedKeysAcrossEscapingAndInvalidUTF8(byteExact: Bool) {
        let spellings = ["", "K", "\u{212A}", "é", "e\u{301}", "~utf8~c3a9", "a//é/", "a//~utf8~c3a9/",
                         "x/\u{301}", "👩‍🚀", "\u{fffd}", "\0", "x~y"]
        let bytes: [[UInt8]] = spellings.map { Array($0.utf8) } + [[0xff], [0xe2, 0x82], [47, 0xff]]
        let stored = bytes.map {
            VirtualRowKeyEncoding.storageKey(String(decoding: $0, as: UTF8.self), byteExact: byteExact)
        }
        let source = VirtualRowKeySource<Void>.utf8 { _, i, emit in
            bytes[i].withUnsafeBufferPointer { emit($0) }
        }
        for i in bytes.indices {
            for previous in stored.map(Optional.some) + [nil] {
                let expected = previous == stored[i] ? nil : stored[i]
                let actual = source.read((), i, byteExact: byteExact, matching: previous)
                #expect(actual == expected)
                if let expected, let actual { #expect(actual.utf8.elementsEqual(expected.utf8)) }
            }
        }
    }

    @Test func omittedRepeatedAndDuplicateEmissions() throws {
        let list: El<Void> = col().virtualRowsKeyWith(3, 20, key: { _, i, emit in
            if i > 0 { emit("ignored"); emit("same-longer-than-a-small-string") }
        }) { _, _ in el().h(20) }
        let source = try #require(list.virtualRowsSource)
        #expect(source.key((), 0) == "")
        #expect(source.storageKey((), 0, matching: "") == nil)
        #expect(source.storageKey((), 0, matching: "different") == "")
        let keys = try #require(source.changedKeys((), previous: nil))
        #expect(keys == ["", "same-longer-than-a-small-string", "same-longer-than-a-small-string"])
        #expect(source.changedKeys((), previous: keys) == nil)
        let rt = Runtime(state: (), viewport: Vec2(100, 80)) { _, _ in
            col().sizeFull().scrollY().child(list)
        }
        _ = rt.frame(at: 0)
        let actual = try #require(rt.virtualLists.values.first?.lastKeys)
        #expect(Set(actual).count == actual.count)
    }
}
