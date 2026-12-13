import Testing
@testable import Rune

@Suite("Virtual rows across key replacements")
struct VirtualRekeyParityTests {
    @Test("Rows revealed by shrinking a pinned list stay quiet until a filter replaces the view")
    func quietReplacements() {
        var list = VirtualListBookkeeping()
        list.viewport = 400
        list.setEstimate(60)
        let keys = (0..<60).map { "r\($0)" }
        list.setKeys(keys, commit: 1, offset: nil)
        list.select(offset: 0, pinned: true, budget: nil)
        #expect(list.range == 28..<60)
        list.shown = Set(list.range.map { list.keys[$0] })
        list.frameBegins()
        list.setKeys(Array(keys.prefix(50)), commit: 2, offset: nil)
        list.select(offset: 0, pinned: true, budget: nil)
        #expect(list.range == 18..<50 && !list.replacedView())
        let quiet = list.mountsQuietly(index: 18, commit: 2)
        #expect(quiet && list.entering.isEmpty)
        list.shown = Set(list.range.map { list.keys[$0] })
        list.frameBegins()
        list.setKeys(["r0", "r1"], commit: 3, offset: 2_600)
        #expect(list.replacedView())
        list.select(offset: 0, pinned: false, budget: nil)
        let enters = list.mountsQuietly(index: 0, commit: 3)
        #expect(!enters && list.entering == ["r0"])
        list.frameBegins()
        list.shown = ["r0", "r1"]
        list.setKeys(["r0", "r1", "r-new"], commit: 4, offset: nil)
        #expect(!list.replacedView())
        let born = list.mountsQuietly(index: 2, commit: 4)
        #expect(!born && list.entering.contains("r-new"))

        let index = VirtualListState(defaultEstimate: 60)
        index.setKeys(keys, commit: 1, viewportHeight: 400)
        index.frameBegins()
        index.setKeys(Array(keys.prefix(50)), commit: 2)
        #expect(index.mountsQuietly(18, commit: 2))
        index.frameBegins()
        index.setKeys(["r0", "r1"], commit: 3, offset: 2_600)
        #expect(index.replacedView() && !index.mountsQuietly(0, commit: 3))
    }

    @Test("Duplicate keys retain their occurrence's height and do not shadow authored suffixes")
    func duplicateRetention() {
        var list = VirtualListBookkeeping()
        list.setEstimate(20)
        list.setKeys(["a", "a", "b"], commit: 1, offset: nil)
        list.setHeight(key: "a#dup1", height: 55)
        list.setKeys(["a", "a", "c"], commit: 2, offset: nil)
        #expect(list.keys == ["a", "a#dup1", "c"])
        #expect(list.height(forKey: "a#dup1") == 55)
        #expect(list.height(forKey: "a") == 20)
    }

    @Test("The eager and indexed paths report the same virtual-key diagnostics", arguments: [false, true])
    func duplicateWarnings(indexed: Bool) throws {
        let keys = ["a", "a", "a#dup1", "b"]
        let runtime = Runtime(state: keys, viewport: Vec2(300, 200)) { rows, _ in
            let stack: El<[String]> = col().key("rows").wFull().growth(.default)
            let body: El<[String]>
            if indexed {
                body = stack.virtualRows(count: rows.count, estimatedRowHeight: 20,
                                         key: { $0[$1] }, build: { text($0[$1]).h(20) })
                    .virtualRowsVersion(0)
            } else {
                body = stack.virtualize(20).children(rows.map { text($0).key($0).h(20) })
            }
            return col().key("scroll").sizeFull().scrollY().child(body)
        }
        _ = runtime.frame(at: 0)
        let list = try #require(runtime.virtualLists.values.first)
        #expect(list.rowPlaces.keys == ["a", "a#dup2", "a#dup1", "b"])
        #expect(runtime.element(byKey: "a#dup1") != nil && runtime.element(byKey: "a#dup2") != nil)
        let expected = "duplicate virtual row key \"a\" under \"scroll/rows\""
        #expect(runtime.keyWarnings.contains { $0.contains(expected) })
    }

    @Test("Prepend and version change retain the visible anchor and measured height")
    func rekeyWithVersion() throws {
        struct Rows {
            var keys = (0..<500).map { "r\($0)" }
            var version = 0
        }
        let runtime = Runtime(state: Rows(), viewport: Vec2(300, 200)) { state, _ in
            let body: El<Rows> = col().key("rows").wFull().growth(.default)
                .virtualRows(count: state.keys.count, estimatedRowHeight: 20,
                             key: { $0.keys[$1] }, build: { _, _ in el().wFull().h(32) })
                .virtualRowsVersion(state.version)
            return col().key("scroll").sizeFull().scrollY().child(body)
        }
        _ = runtime.frame(at: 0)
        runtime.update(at: 0.001) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 2_000) }
        for step in 1...8 { _ = runtime.frame(at: Double(step) / 60) }
        let row = try #require(runtime.elements().first { node in
            guard let key = node.key else { return false }
            return key.first == "r" && Int(key.dropFirst()) != nil && node.visible[3] > 0
        })
        let key = try #require(row.key)
        runtime.update(at: 0.14) { state, _ in
            state.keys.insert(contentsOf: (0..<10).map { "pre\($0)" }, at: 0)
            state.version += 1
        }
        _ = runtime.frame(at: 0.15)
        let next = try #require(runtime.elements().first { $0.path == row.path && !$0.exiting })
        #expect(abs(next.rect[1] - row.rect[1]) < 0.5)
        #expect(runtime.virtualLists.values.first?.measuredByKey[key] == 32)
    }
}
