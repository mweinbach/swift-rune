// examples/react-port/src/lib.rs
import Foundation
import Rune

public struct InboxItem: Sendable, Equatable {
    public let id: UInt64
    public let title, sender, body: String
    public var unread: Bool

    public init(id: UInt64, title: String, sender: String, body: String, unread: Bool) {
        self.id = id
        self.title = title
        self.sender = sender
        self.body = body
        self.unread = unread
    }
}

public enum LoadState: Sendable, Equatable {
    case loading
    case ready([InboxItem])
    case error(String)
}

public struct InboxState {
    public var load = LoadState.loading
    public var filter = TextEdit()
    public var selected: UInt64?
    public var nextID: UInt64 = 5
    public var modalOpen = false
    public var draftTitle = TextEdit()
    public var draftBody = TextEdit()
    public var formError: String?
    public let loader = Latest<LoadState>()
    public var loadDelay: Duration
    public var failNextLoad = false

    static let serviceError = "Could not reach inbox service. Check your connection and retry."
    public static let seedItems = [
        InboxItem(id: 1, title: "Design review notes", sender: "Maya Lin",
                  body: "Updated the spacing tokens and confirmed the narrow-viewport flex rules.", unread: true),
        InboxItem(id: 2, title: "Release checklist", sender: "Devon Brooks",
                  body: "All headless tree snapshots are green; ready to cut the build.", unread: true),
        InboxItem(id: 3, title: "Accessibility audit", sender: "Priya Nair",
                  body: "Verified modal focus return, Escape dismissal, and live-region alerts.", unread: false),
        InboxItem(id: 4, title: "Q4 roadmap sync", sender: "Sam Rivera",
                  body: "Porting the inbox surface first, then moving on to settings and search.", unread: false),
    ]

    public init(delay: Duration = .milliseconds(80)) { loadDelay = delay }

    public mutating func beginLoad() {
        load = .loading
        selected = nil
        loader.request((loadDelay, failNextLoad)) { delay, fail in
            #if !os(WASI)
            if delay > .zero {
                let parts = delay.components
                Thread.sleep(forTimeInterval: Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
            }
            #endif
            return fail ? .error(Self.serviceError) : .ready(Self.seedItems)
        }
        failNextLoad = false
    }

    public mutating func poll(_ tx: inout Tx) -> Bool {
        guard let result = loader.take() else { return false }
        load = result
        if case .ready(let items) = result { selected = items.first?.id } else { selected = nil }
        tx.instant()
        return true
    }

    public var visibleItems: [InboxItem] {
        guard case .ready(let items) = load else { return [] }
        let needle = filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return items }
        // Match the byte-wise ASCII fold used by the Rust sample.
        func fold(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
        let query = needle.utf8.map(fold)
        func matches(_ s: String) -> Bool {
            s.utf8.lazy.map(fold).contains(query)
        }
        return items.filter { matches($0.title) || matches($0.sender) || matches($0.body) }
    }

    public var selectedItem: InboxItem? {
        let rows = visibleItems
        return rows.first { $0.id == selected } ?? rows.first
    }

    mutating func select(_ id: UInt64, _ tx: inout Tx) {
        selected = id
        if case .ready(var items) = load, let index = items.firstIndex(where: { $0.id == id }) {
            items[index].unread = false
            load = .ready(items)
        }
        tx.scrollIntoView("item-\(id)")
    }

    mutating func toggleUnread(_ id: UInt64) {
        guard case .ready(var items) = load, let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].unread.toggle()
        load = .ready(items)
    }

    mutating func deleteSelected(_ tx: inout Tx) {
        guard case .ready(var items) = load, let item = selectedItem else { return }
        var visible = visibleItems
        guard let index = visible.firstIndex(where: { $0.id == item.id }) else { return }
        visible.remove(at: index)
        items.removeAll { $0.id == item.id }
        load = .ready(items)
        selected = (index < visible.count ? visible[index] : visible.last)?.id
        tx.announce("Deleted \(item.title)", .polite)
        if let selected { tx.focus("item-\(selected)", ring: true) }
        else { tx.focus("filter", ring: false) }
    }

    mutating func openModal() {
        draftTitle.replaceText("")
        draftBody.replaceText("")
        formError = nil
        modalOpen = true
    }

    mutating func closeModal(_ tx: inout Tx) {
        modalOpen = false
        formError = nil
        tx.focus("new-item", ring: true)
    }

    mutating func submitModal(_ tx: inout Tx) {
        let title = draftTitle.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            formError = "Title is required"
            tx.announce("Title is required", .assertive)
            tx.focus("draft-title", ring: true)
            return
        }
        let notes = draftBody.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = InboxItem(id: nextID, title: title, sender: "You",
                             body: notes.isEmpty ? "No description provided." : notes, unread: true)
        nextID += 1
        if case .ready(var items) = load {
            items.insert(item, at: 0)
            load = .ready(items)
        } else { load = .ready([item]) }
        selected = item.id
        modalOpen = false
        formError = nil
        tx.announce("Added \(title)", .polite)
        tx.focus("item-\(item.id)", ring: true)
    }

    mutating func scene(_ state: LoadState) {
        loader.cancel()
        load = state
        if case .ready(let items) = state { selected = items.first?.id } else { selected = nil }
        modalOpen = false
    }
}
